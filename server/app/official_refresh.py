from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import datetime, timedelta, timezone
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import sqlite3
from threading import Event
from time import sleep
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


DETAIL = "https://hongguoduanju.com/detail"
HOSTS = {"hongguoduanju.com", "www.hongguoduanju.com", "novelquickapp.com", "www.novelquickapp.com"}
MAX_SEASON = 100
MAX_DOCUMENT_BYTES = 4_000_000
CHINA_TIME = timezone(timedelta(hours=8))
ROUTER = re.compile(r"\b_ROUTER_DATA\s*=\s*")
ID_PATTERN = re.compile(r"[0-9]{10,24}")
SEASON_SUFFIX = re.compile(r"(?:第\s*)?([0-9]{1,3}|[零〇一二两三四五六七八九十百]+)\s*[季部]\s*$")
DIGITS = dict(zip("零一二三四五六七八九", range(10))) | {"〇": 0, "两": 2}


def official_id(value):
    text = str(value) if isinstance(value, (str, int)) else ""
    return text if ID_PATTERN.fullmatch(text) else None


def approved_url(url):
    try:
        parts = urlsplit(url)
        return (
            parts.scheme == "https" and parts.hostname in HOSTS
            and parts.port in (None, 443) and parts.username is None and parts.password is None
        )
    except (TypeError, ValueError, AttributeError):
        return False


def detail_url(identifier):
    return f"{DETAIL}?series_id={identifier}"


def detail_id(url):
    if not approved_url(url):
        return None
    parts = urlsplit(url)
    if parts.hostname not in {"hongguoduanju.com", "www.hongguoduanju.com"} or parts.path != "/detail":
        return None
    return official_id(parse_qs(parts.query).get("series_id", [""])[0])


def season_number(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, int) or isinstance(value, str) and len(value) <= 3 and value.isascii() and value.isdecimal():
        number = int(value)
    elif isinstance(value, str) and all(ch in DIGITS or ch in "十百" for ch in value):
        number, digit = 0, None
        for char in value:
            if char in DIGITS:
                digit = DIGITS[char]
            else:
                number += (digit if digit is not None else 1) * {"十": 10, "百": 100}[char]
                digit = None
        number += digit or 0
    else:
        return None
    return number if 1 <= number <= MAX_SEASON else None


def title_season(title):
    match = SEASON_SUFFIX.search(title)
    return season_number(match[1]) if match else None


def positive_count(value):
    if isinstance(value, str) and value.isascii() and value.isdecimal() and len(value) <= 6:
        value = int(value)
    return value if type(value) is int and 0 < value <= 100_000 else None


class PublicRedirects(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not approved_url(newurl):
            raise ValueError("redirect_outside_official_sources")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.streams = {}

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        if tag == "script" and attributes.get("data-fn-name") == "r":
            try:
                args = json.loads(attributes.get("data-fn-args") or "")
            except ValueError:
                return
            if isinstance(args, list) and len(args) == 3 and isinstance(args[2], dict):
                if isinstance(args[0], str) and isinstance(args[1], str):
                    self.streams[(args[0], args[1])] = args[2]


def parse_page(body):
    result = Page()
    result.feed(body)
    match = ROUTER.search(body)
    if not match:
        return {}, result
    router, _ = json.JSONDecoder().raw_decode(body[match.end():].lstrip())
    return router.get("loaderData", {}), result


class PublicSource:
    def __init__(self):
        self.rate_limited = Event()
        self.search_unavailable = Event()

    def get(self, url, accept="text/html"):
        if not approved_url(url):
            raise ValueError("unsupported_source")
        if self.rate_limited.is_set():
            raise ValueError("rate_limit_reached")
        sleep(0.3)
        opener = build_opener(PublicRedirects())
        request = Request(url, headers={"User-Agent": "RedFruitTracker/1.0", "Accept": accept})
        try:
            with opener.open(request, timeout=8) as response:
                body = response.read(MAX_DOCUMENT_BYTES + 1)
                if len(body) > MAX_DOCUMENT_BYTES:
                    raise ValueError("page_too_large")
                return body.decode("utf-8")
        except HTTPError as error:
            if error.code == 429:
                self.rate_limited.set()
            error.close()
            raise ValueError(f"http_{error.code}") from None

    def detail(self, identifier):
        loader, page = parse_page(self.get(detail_url(identifier)))
        route = loader.get("detail_page") or {}
        detail = route.get("seriesDetail") or {}
        if official_id(detail.get("series_id")) != identifier:
            raise ValueError("unverified_detail_identity")
        season = detail.get("season_info") or {}
        info = detail.get("series_episode_info") or {}
        title = detail.get("series_name") or ""
        first = positive_count(detail.get("episode_cnt"))
        second = positive_count(info.get("episode_cnt"))
        count = (first or second) if not (first and second and first != second) else None
        social = route.get("seriesSocialInfo") or page.streams.get(("detail_page", "seriesSocialInfo"), {})
        recommendations = route.get("recommendations") or page.streams.get(("detail_page", "recommendations"), {})
        related = {}
        for key in ("relatedDramas", "relatedItems", "videoList"):
            for item in recommendations.get(key) or []:
                candidate = official_id(item.get("series_id"))
                label = item.get("series_name") or item.get("title") or ""
                if candidate and isinstance(label, str) and (number := title_season(label)):
                    related[candidate] = number
        return {
            "officialID": identifier, "groupID": official_id(season.get("series_group_id")),
            "season": season_number(season.get("season_number")) or title_season(title),
            "publishedCount": count, "matchingCounters": first is not None and first == second,
            "title": title, "intro": detail.get("series_intro"), "cover": detail.get("series_cover"),
            "rating": social.get("rating"), "ratingCount": social.get("rating_count"),
            "heat": social.get("hot_score_data"), "sourceURL": detail_url(identifier), "related": related,
        }

    def resolve(self, url):
        if identifier := detail_id(url):
            return identifier
        loader, page = parse_page(self.get(url))
        for route_name in ("video-detail-share_page", "video-animation-share_page"):
            route = loader.get(route_name) or {}
            params = route.get("rpcRequestParams") or {}
            if identifier := official_id(params.get("series_id")):
                return identifier
            data = page.streams.get((route_name, "pageData")) or route.get("pageData") or {}
            series = data.get("series_data") or {}
            for name in ("series_id", "book_id", "video_id"):
                if identifier := official_id(series.get(name)):
                    return identifier
        raise ValueError("share_missing_official_id")

    def search(self, title):
        if self.search_unavailable.is_set():
            raise ValueError("official_search_unavailable")
        base_title = SEASON_SUFFIX.sub("", title).strip()
        if not base_title:
            return {}
        candidates = {}
        for page in range(1, MAX_SEASON + 1):
            query = urlencode({"query": base_title} if page == 1 else {"query": base_title, "page": page})
            try:
                result = json.loads(self.get(f"https://hongguoduanju.com/api/search/result?{query}", "application/json"))
            except ValueError as error:
                if str(error) in {"http_403", "http_444", "http_404"}:
                    self.search_unavailable.set()
                raise
            rows = result.get("searchList")
            if not isinstance(rows, list):
                self.search_unavailable.set()
                raise ValueError("official_search_missing_results")
            for row in rows:
                video = row.get("video_data") or {}
                identifier = official_id(video.get("series_id"))
                name = video.get("series_title") or video.get("series_name") or video.get("title") or ""
                if identifier and SEASON_SUFFIX.sub("", name).strip() == base_title and (number := title_season(name)):
                    candidates[identifier] = number
            total = result.get("totalPages") or page
            if type(total) is not int or not (page < total or result.get("hasMore") is True):
                break
        return candidates


def error_label(error):
    return str(error) if type(error) is ValueError and re.fullmatch(r"[a-z0-9_]+", str(error)) else type(error).__name__


def collect(work, seasons, source):
    identifier = work["sourceSeriesID"]
    result = {"sourceSeriesID": identifier, "title": work.get("title", ""), "seasons": {}, "issues": []}
    known, pages = {}, {}
    for season in seasons:
        url = season.get("sourceURL")
        if not url or season.get("isManualSeason") or season.get("isUnverifiedSeason"):
            continue
        child_id = detail_id(url)
        number = season_number(season.get("seasonNumber"))
        if child_id and number:
            known.setdefault(child_id, set()).add(number)

    primary = None
    try:
        primary = source.resolve(work.get("sourceURL") or "")
    except (ValueError, OSError, AttributeError, TypeError) as error:
        result["issues"].append(f"分享链接：{error_label(error)}")

    def fetch(child_id):
        try:
            return source.detail(child_id)
        except (ValueError, OSError, AttributeError, TypeError) as error:
            result["issues"].append(f"详情 {child_id}：{error_label(error)}")
            return None

    if primary:
        page = fetch(primary)
        if page:
            pages[primary] = page
    for child_id in known:
        if child_id != primary and (page := fetch(child_id)):
            pages[child_id] = page

    anchor = pages.get(primary)
    expected_group = anchor["groupID"] if anchor else None
    if not expected_group:
        groups = {page["groupID"] for page in pages.values() if page["groupID"]}
        if len(groups) == 1:
            expected_group = next(iter(groups))
        elif len(groups) > 1:
            result["issues"].append("已存各季链接对应多个官方分组")
            return result

    candidates = {}
    if expected_group:
        for page in pages.values():
            if page["groupID"] == expected_group:
                candidates.update(page["related"])
        search_page = anchor or next((page for page in pages.values() if page["groupID"] == expected_group), None)
        if search_page and search_page["title"]:
            try:
                candidates.update(source.search(search_page["title"]))
            except (ValueError, OSError, AttributeError, TypeError) as error:
                result["issues"].append(f"新季搜索：{error_label(error)}")

    placed = set()
    ambiguous = set()
    for child_id, page in pages.items():
        if expected_group and page["groupID"] and page["groupID"] != expected_group:
            result["issues"].append(f"详情 {child_id}：官方分组不符")
            continue
        numbers = known.get(child_id, set())
        if page["season"] and numbers and page["season"] not in numbers:
            result["issues"].append(f"详情 {child_id}：官方季号与已存链接不一致")
            continue
        number = page["season"] or (next(iter(numbers)) if len(numbers) == 1 else None)
        if number is None and not known and child_id == primary and not seasons:
            number = 1
        if number is None and child_id == primary and len(seasons) == 1 and seasons[0].get("sourceURL") == work.get("sourceURL"):
            number = season_number(seasons[0].get("seasonNumber"))
        if number:
            key = str(number)
            if key in result["seasons"]:
                ambiguous.add(key)
            result["seasons"][key] = page
            placed.add(child_id)
        else:
            result["issues"].append(f"详情 {child_id}：季号待核对")

    for child_id, hint in sorted(candidates.items(), key=lambda item: item[1])[:MAX_SEASON]:
        if child_id in placed or child_id in pages or child_id in known:
            continue
        page = fetch(child_id)
        if not page or page["groupID"] != expected_group or page["season"] != hint:
            continue
        key = str(hint)
        if key in result["seasons"]:
            ambiguous.add(key)
        result["seasons"][key] = page

    for key in ambiguous:
        del result["seasons"][key]
        result["issues"].append(f"第 {key} 季：官方详情对应多个条目")
    for page in result["seasons"].values():
        page.pop("related", None)
    if not result["seasons"]:
        result["issues"].append("没有可核实的官方季")
    return result


def stored_counts(seasons):
    result = {}
    for season in seasons:
        if not season.get("isManualSeason") and not season.get("isUnverifiedSeason"):
            number = season_number(season.get("seasonNumber"))
            count = positive_count(season.get("episodeCount"))
            if number and count:
                result[str(number)] = count
    return result


def record_observations(connection, result, seeds, now):
    identifier = result["sourceSeriesID"]
    old_row = connection.execute("SELECT payload FROM latest WHERE id = ?", (identifier,)).fetchone()
    old = json.loads(old_row[0]) if old_row else {}
    official = old.get("seasons", {})
    pending = old.get("pendingLower", {})
    changes = []
    checked_day = now.astimezone(CHINA_TIME).date().isoformat()
    for number, observed in result["seasons"].items():
        previous = official.get(number) or {}
        count = observed["publishedCount"]
        before = previous.get("publishedCount", seeds.get(number))
        if previous and previous["officialID"] != observed["officialID"]:
            result["issues"].append(f"第 {number} 季：官方作品 ID 发生变化，待核对")
            continue
        if count is None:
            result["issues"].append(f"第 {number} 季：官方集数缺失或存在冲突")
            continue
        if before is not None and count < before:
            prior = pending.get(number)
            confirmed = (
                observed["matchingCounters"] and prior is not None
                and prior["officialID"] == observed["officialID"] and prior["count"] == count
                and prior["day"] < checked_day
            )
            if not confirmed:
                result["issues"].append(f"第 {number} 季：{before} → {count} 待复核")
                if observed["matchingCounters"]:
                    pending[number] = {"count": count, "day": checked_day, "officialID": observed["officialID"]}
                continue
        pending.pop(number, None)
        official[number] = observed | {"checkedAt": now.isoformat()}
        if count != before:
            changes.append((identifier, int(number), before, count, now.isoformat()))
    connection.executemany(
        "INSERT INTO count_changes (id, season, previous_count, current_count, changed_at) VALUES (?, ?, ?, ?, ?)",
        changes,
    )
    state = result | {"seasons": official, "pendingLower": pending, "checkedAt": now.isoformat()}
    connection.execute(
        "INSERT INTO latest (id, payload) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload",
        (identifier, json.dumps(state, ensure_ascii=False)),
    )
    return len(changes)


def run(data_dir, limit=None, preview=False):
    input_uri = (data_dir / "redfruittracker.sqlite3").resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(input_uri, uri=True, timeout=8)) as connection:
        row = connection.execute(
            "SELECT payload FROM records WHERE id = ? AND record_type = ?",
            ("library-snapshot", "librarySnapshot"),
        ).fetchone()
    if not row:
        raise RuntimeError("library_snapshot_missing")
    library = json.loads(row[0])
    works = library["series"]
    known = {}
    for season in library.get("seasons", []):
        known.setdefault(season["sourceSeriesID"], []).append(season)
    if limit is not None:
        works = sorted(works, key=lambda work: -len(known.get(work["sourceSeriesID"], [])))[:limit]

    destination = ":memory:" if preview else data_dir / "official-refresh.sqlite3"
    now = datetime.now(timezone.utc)
    source = PublicSource()
    summary = {"checked": 0, "withVerifiedSeasons": 0, "withIssues": 0, "changes": 0, "scheduledWorks": len(works)}
    with closing(sqlite3.connect(destination, timeout=10)) as connection, ThreadPoolExecutor(max_workers=2) as workers:
        connection.executescript("""
            CREATE TABLE IF NOT EXISTS latest (
                id TEXT PRIMARY KEY, payload TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS count_changes (
                id TEXT NOT NULL, season INTEGER NOT NULL, previous_count INTEGER,
                current_count INTEGER NOT NULL, changed_at TEXT NOT NULL
            );
        """)

        def fetch_work(work):
            identifier = work["sourceSeriesID"]
            try:
                return collect(work, known.get(identifier, []), source)
            except (ValueError, OSError, AttributeError, TypeError) as error:
                return {
                    "sourceSeriesID": identifier, "title": work.get("title", ""),
                    "seasons": {}, "issues": [f"读取作品资料：{error_label(error)}"],
                }

        for result in workers.map(fetch_work, works):
            with connection:
                changes = record_observations(connection, result, stored_counts(known.get(result["sourceSeriesID"], [])), now)
            summary["checked"] += 1
            summary["withVerifiedSeasons"] += any(s["publishedCount"] is not None for s in result["seasons"].values())
            summary["withIssues"] += bool(result["issues"])
            summary["changes"] += changes
            if preview:
                issues = "; ".join(result["issues"])
                print(f"{result['title']}: 已核对 {len(result['seasons'])} 季，变化 {changes} 项。{issues}", flush=True)
    print(json.dumps(summary, ensure_ascii=False), flush=True)
    if works and not summary["withVerifiedSeasons"]:
        raise RuntimeError("no_verified_official_seasons")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--preview", action="store_true")
    parser.add_argument("--limit", type=int)
    args = parser.parse_args()
    if args.limit is not None and (args.limit < 1 or not args.preview):
        parser.error("--limit requires --preview and a positive count")
    run(Path(os.environ.get("RFT_DATA_DIR", "/var/lib/redfruittracker")), args.limit, args.preview)
