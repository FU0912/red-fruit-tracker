import XCTest

final class RedFruitTrackerUITests: XCTestCase {
    func testPerformanceRecordingContinuesAfterClosingThePanel() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        let menu = app.buttons["file-backup-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let diagnostics = app.buttons["performance-diagnostics-menu"]
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 5))
        diagnostics.tap()

        let start = app.buttons["performance-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        app.tabBars.buttons["统计"].tap()
        XCTAssertTrue(app.buttons["tag-statistics-overview-link"].waitForExistence(timeout: 5))
        app.tabBars.buttons["书架"].tap()
        menu.tap()
        diagnostics.tap()

        let stop = app.buttons["停止记录"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.tap()
        let copy = app.buttons["performance-copy"]
        if !copy.exists { app.swipeUp() }
        XCTAssertTrue(copy.exists)
        XCTAssertTrue(copy.isEnabled)
        XCTAssertTrue(app.buttons["performance-export"].isEnabled)
    }

    func testUnsignedBuildStaysOpenWithoutCloudKitEntitlement() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.textFields["library-search-field"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["file-backup-menu"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["cloud-backup-status"].exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testLibraryKeepsAdditionOrderAfterOlderWorkWasUpdated() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-order"]
        app.launch()

        let newer = app.buttons["series-card-order-newer"]
        let older = app.buttons["series-card-order-older"]
        XCTAssertTrue(newer.waitForExistence(timeout: 5))
        XCTAssertTrue(older.exists)
        XCTAssertFalse(app.staticTexts["series-added-at"].exists)
        XCTAssertLessThan(newer.frame.minY, older.frame.minY,
                          "Refreshing an older work must never move it ahead of a newly added work.")
    }

    func testLibraryEmptyStateScreenshot() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-empty"]
        app.launch()

        XCTAssertTrue(app.staticTexts["library-header-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["library-search-field"].exists)
        XCTAssertTrue(app.staticTexts["还没有记录"].waitForExistence(timeout: 5))
        let emptyAdd = app.buttons["empty-add-series-button"].firstMatch
        XCTAssertTrue(emptyAdd.exists)

        emptyAdd.tap()
        XCTAssertTrue(app.navigationBars["添加作品"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["红果分享链接"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["作品名称"].exists)
        XCTAssertTrue(app.buttons["保存"].exists)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "library-empty-state"
        attachment.lifetime = .keepAlways
        add(attachment)

        let personalRating = app.textFields["add-personal-rating"]
        for _ in 0..<3 where !personalRating.exists {
            app.swipeUp()
        }
        XCTAssertTrue(personalRating.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["add-personal-review"].exists)
    }

    func testOnlyRefreshButtonStartsLibraryRefresh() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture", "--ui-testing-refresh"]
        app.launch()

        let searchField = app.textFields["library-search-field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["file-backup-menu"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["cloud-backup-status"].exists)
        let title = app.staticTexts["library-header-title"]
        title.tap()
        let progress = app.descendants(matching: .any)["library-refresh-progress"]
        XCTAssertFalse(progress.exists)

        searchField.tap()
        XCTAssertFalse(app.navigationBars["搜索作品"].exists)
        searchField.typeText("no-such-work")
        XCTAssertTrue(app.staticTexts["没有匹配的作品"].waitForExistence(timeout: 5))
        searchField.typeText("\n")
        XCTAssertFalse(progress.exists)

        let refreshButton = app.buttons["library-refresh-button"]
        XCTAssertTrue(refreshButton.waitForExistence(timeout: 5))
        refreshButton.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let stopButton = app.buttons["library-refresh-cancel"]
        XCTAssertTrue(stopButton.waitForExistence(timeout: 5))
        stopButton.tap()
        XCTAssertFalse(progress.exists)
    }

    func testSeriesCardAndDetailLayoutScreenshot() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        XCTAssertTrue(app.staticTexts["library-header-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["library-search-field"].exists)
        XCTAssertFalse(app.navigationBars["漫剧记录"].exists)

        let title = app.staticTexts["反派二代目，女主全都坏掉了"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))

        let cardButton = app.buttons["series-card-ui-fixture-series"].firstMatch
        XCTAssertTrue(cardButton.exists)

        let floatingAdd = app.buttons["add-series-button"].firstMatch
        XCTAssertTrue(floatingAdd.exists)
        XCTAssertGreaterThanOrEqual(floatingAdd.frame.width, 52)
        XCTAssertGreaterThanOrEqual(floatingAdd.frame.height, 52)
        XCTAssertGreaterThan(floatingAdd.frame.minX, app.windows.firstMatch.frame.midX)

        let libraryList = app.descendants(matching: .any)["library-list"].firstMatch
        XCTAssertTrue(libraryList.exists)
        libraryList.swipeUp()
        XCTAssertFalse(app.staticTexts["library-header-title"].isHittable)
        XCTAssertFalse(app.textFields["library-search-field"].isHittable)
        libraryList.swipeDown()
        XCTAssertTrue(app.staticTexts["library-header-title"].waitForExistence(timeout: 5))

        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(floatingAdd.frame.maxY, tabBar.frame.minY + 4)

        floatingAdd.press(forDuration: 0.7)
        XCTAssertTrue(app.navigationBars["添加作品"].waitForExistence(timeout: 5))
        app.navigationBars["添加作品"].buttons["取消"].tap()
        XCTAssertTrue(cardButton.waitForExistence(timeout: 5))

        let libraryCover = app.descendants(matching: .any)["series-card-cover"].firstMatch
        let libraryTitle = app.staticTexts["series-card-title"].firstMatch
        XCTAssertTrue(libraryCover.exists)
        XCTAssertTrue(libraryTitle.exists)
        XCTAssertLessThanOrEqual(libraryCover.frame.width, 100)
        XCTAssertGreaterThan(libraryCover.frame.height, libraryCover.frame.width)
        XCTAssertGreaterThanOrEqual(libraryTitle.frame.minX, libraryCover.frame.maxX - 4)
        XCTAssertFalse(app.staticTexts["共1季"].exists)
        XCTAssertFalse(app.staticTexts["共189集"].exists)
        XCTAssertFalse(app.staticTexts["看到第1季 · 第1集"].exists)

        let heat = app.descendants(matching: .any)["series-card-heat"].firstMatch
        let completionStatus = app.descendants(matching: .any)["series-card-completion-status"].firstMatch
        let shelfState = app.descendants(matching: .any)["series-card-shelf-state"].firstMatch
        XCTAssertTrue(heat.exists)
        XCTAssertTrue(completionStatus.exists)
        XCTAssertTrue(shelfState.exists)

        let libraryScreenshot = XCUIScreen.main.screenshot()
        let libraryAttachment = XCTAttachment(screenshot: libraryScreenshot)
        libraryAttachment.name = "series-library-card"
        libraryAttachment.lifetime = .keepAlways
        add(libraryAttachment)

        XCTAssertTrue(cardButton.exists)
        cardButton.swipeLeft()
        XCTAssertTrue(app.buttons["删除"].waitForExistence(timeout: 2))
        app.buttons["删除"].tap()
        XCTAssertTrue(app.alerts["删除这部漫剧？"].waitForExistence(timeout: 2))
        app.alerts.buttons["取消"].tap()

        cardButton.tap()

        XCTAssertTrue(app.staticTexts["基本信息"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["全189集"].exists)
        XCTAssertTrue(app.staticTexts["我的评分与点评"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["open-red-fruit-button"].exists)
        let copyTitle = app.buttons["copy-series-title"]
        XCTAssertTrue(copyTitle.exists)
        copyTitle.tap()
        XCTAssertFalse(app.staticTexts["修改自动保存"].exists)
        XCTAssertFalse(app.buttons["heat-chart-style"].exists)
        let personalRating = app.descendants(matching: .any)["personal-rating-score"].firstMatch
        XCTAssertTrue(personalRating.exists)
        XCTAssertTrue(app.textFields["personal-rating-input"].exists)
        XCTAssertFalse(app.buttons["detail-keyboard-next"].exists)
        XCTAssertFalse(app.sliders.firstMatch.exists)
        XCTAssertFalse(app.staticTexts["选集"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["detail-season-selector"].exists)
        XCTAssertFalse(app.staticTexts["已看 1 / 共189集"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["official-rating"].exists)
        let officialHeat = app.descendants(matching: .any)["official-heat"].firstMatch
        XCTAssertTrue(officialHeat.exists)
        XCTAssertTrue(officialHeat.label.contains("3930万"))
        let officialTags = app.descendants(matching: .any)["official-tags"]
        XCTAssertTrue(officialTags.exists)
        XCTAssertTrue(officialTags.descendants(matching: .any)["detail-tag-修仙"].exists)
        XCTAssertFalse(app.textFields["episode-progress-input"].exists)
        XCTAssertFalse(app.buttons["第1集，已看，当前"].exists)
        XCTAssertFalse(app.buttons["第1集到第100集"].exists)
        XCTAssertFalse(app.buttons["第101集到第189集"].exists)

        let detailCover = app.descendants(matching: .any)["series-detail-cover"].firstMatch
        let detailTitle = app.buttons["copy-series-title"].firstMatch
        XCTAssertTrue(detailCover.exists)
        XCTAssertTrue(detailTitle.exists)
        XCTAssertLessThanOrEqual(detailCover.frame.width, 140)
        XCTAssertGreaterThan(detailCover.frame.height, detailCover.frame.width)
        XCTAssertGreaterThanOrEqual(detailTitle.frame.minX, detailCover.frame.maxX - 4)

        XCTAssertTrue(app.descendants(matching: .any)["official-rating"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["official-heat"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["official-tags"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["completion-status"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["detail-shelf-state"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["official-trend-section"].exists)
        XCTAssertGreaterThanOrEqual(
            app.descendants(matching: .any)["official-rating"].frame.minX,
            detailCover.frame.maxX - 4
        )
        XCTAssertGreaterThanOrEqual(
            app.descendants(matching: .any)["official-heat"].frame.minX,
            detailCover.frame.maxX - 4
        )

        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "series-detail-layout"
        attachment.lifetime = .keepAlways
        add(attachment)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["library-header-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["library-search-field"].exists)
        XCTAssertFalse(app.navigationBars["漫剧记录"].exists)
        XCTAssertTrue(app.staticTexts["反派二代目，女主全都坏掉了"].firstMatch.exists)

        app.tabBars.buttons["统计"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["stats-filter-watching"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["season-change-log-link"].exists)
    }

    func testNextSeasonDateCanBeScheduledAndClearedFromLibrary() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        let card = app.buttons["series-card-ui-fixture-series"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        let dateRow = app.buttons["next-season-date-picker"]
        XCTAssertTrue(dateRow.waitForExistence(timeout: 5))
        dateRow.tap()
        XCTAssertTrue(app.navigationBars["预约下一季"].waitForExistence(timeout: 3))

        let targetDate = upcomingFifthDay()
        let currentComponents = Calendar.current.dateComponents([.year, .month], from: Date())
        let targetComponents = Calendar.current.dateComponents([.year, .month, .day], from: targetDate)
        if currentComponents.year != targetComponents.year || currentComponents.month != targetComponents.month {
            app.buttons["appointment-next-month"].tap()
        }
        let dayIdentifier = String(
            format: "appointment-day-%04d-%02d-%02d",
            targetComponents.year!,
            targetComponents.month!,
            targetComponents.day!
        )
        let targetDay = app.buttons[dayIdentifier]
        targetDay.tap()
        XCTAssertEqual(targetDay.value as? String, "已选")
        XCTAssertTrue(app.navigationBars["预约下一季"].exists)
        app.buttons["appointment-confirm"].tap()
        XCTAssertFalse(app.navigationBars["预约下一季"].waitForExistence(timeout: 1))
        XCTAssertEqual(dateRow.value as? String, "\(targetComponents.month!)月\(targetComponents.day!)日")

        dateRow.tap()
        XCTAssertTrue(app.navigationBars["预约下一季"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons[dayIdentifier].value as? String, "已选")
        app.navigationBars.buttons["取消"].tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(card.exists)
        XCTAssertFalse(app.buttons["series-card-next-season-date"].exists)

        app.tabBars.buttons["统计"].tap()
        app.buttons["stats-filter-appointments"].tap()
        XCTAssertTrue(app.navigationBars["我的预约"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["update-notification-segment"].exists)
        XCTAssertTrue(app.buttons["update-notification-edit"].exists)
    }

    func testManualAddButtonOpensTheAddForm() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        let addButton = app.buttons["add-series-button"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))

        addButton.press(forDuration: 0.7)
        XCTAssertTrue(app.navigationBars["添加作品"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertFalse(app.navigationBars["添加作品"].waitForExistence(timeout: 1))

        XCTAssertFalse(app.buttons["library-paste-share"].exists)
    }

    func testStatisticsShowsWatchedWorkTagDistribution() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        app.tabBars.buttons["统计"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["tag-distribution-chart"].waitForExistence(timeout: 5))
        let distributedWorkCount = app.descendants(matching: .any)["tag-distribution-work-count"]
        XCTAssertTrue(distributedWorkCount.waitForExistence(timeout: 5))
        XCTAssertEqual(distributedWorkCount.label, "5")
        let periodControl = app.segmentedControls.firstMatch
        XCTAssertTrue(periodControl.waitForExistence(timeout: 5))
        XCTAssertTrue(periodControl.buttons["本月"].exists)
        XCTAssertTrue(periodControl.buttons["按年"].exists)
        XCTAssertFalse(periodControl.buttons["本季度"].exists)
        let yearMenu = app.descendants(matching: .any)["tag-statistics-year-menu"]
        XCTAssertTrue(yearMenu.waitForExistence(timeout: 5))
        periodControl.buttons["按年"].tap()
        yearMenu.tap()
        let currentYear = Calendar.current.component(.year, from: Date())
        let currentYearOption = app.descendants(matching: .any)["tag-statistics-year-\(currentYear)"]
        XCTAssertTrue(currentYearOption.waitForExistence(timeout: 3))
        currentYearOption.tap()
        XCTAssertEqual((yearMenu.value as? String)?.replacingOccurrences(of: ",", with: ""), "\(currentYear)年")
    }

    func testTagRankingOpensFromChart() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        app.tabBars.buttons["统计"].tap()
        let ranking = app.navigationBars["观看类型排行"]
        let chart = app.buttons["tag-statistics-overview-link"]
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        chart.tap()
        XCTAssertTrue(ranking.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tag-ranking-测试"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tag-ranking-测试"].label.contains("%"))
    }

    func testCharacterRatingsCanBeAddedMentionedAndRankedByIdentity() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        let card = app.buttons["series-card-ui-fixture-series"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        let addCharacter = app.buttons["add-character-review"]
        try bringCharacterControlIntoView(addCharacter, in: app)
        addCharacter.tap()
        let unnamedCharacter = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "character-summary-", "未命名角色"
        )).firstMatch
        XCTAssertTrue(unnamedCharacter.waitForExistence(timeout: 5))
        let summaryID = unnamedCharacter.identifier
        let newCharacter = app.buttons[summaryID]
        XCTAssertEqual(newCharacter.value as? String, "已展开")

        let characterID = String(summaryID.dropFirst("character-summary-".count))
        try bringCharacterControlIntoView(newCharacter, in: app)
        newCharacter.tap()
        XCTAssertEqual(newCharacter.value as? String, "已收起")
        let nameButton = app.buttons["edit-character-name-\(characterID)"]
        try bringCharacterControlIntoView(nameButton, in: app)
        nameButton.tap()
        let name = app.textFields["character-name-\(characterID)"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["添加角色"].exists)
        name.typeText("Luna\n")
        XCTAssertTrue(nameButton.waitForExistence(timeout: 5))
        XCTAssertEqual(nameButton.label, "Luna")

        let identity = app.buttons["character-identity-\(characterID)"]
        identity.tap()
        app.buttons["女配"].tap()
        XCTAssertEqual(identity.label, "女配")

        let score = app.textFields["character-rating-\(characterID)-input"]
        score.tap()
        score.typeText("9.4")
        newCharacter.tap()
        XCTAssertEqual(score.value as? String, "9.4")
        XCTAssertEqual(newCharacter.value as? String, "已展开")

        let characterReview = app.textViews["character-review-\(characterID)"]
        XCTAssertTrue(characterReview.waitForExistence(timeout: 5))
        for _ in 0..<3 where !characterReview.isHittable { app.swipeUp() }
        XCTAssertTrue(characterReview.isHittable)
        characterReview.tap()
        characterReview.typeText("@")
        let firstMention = app.buttons["review-mention-ui-fixture-male-lead"]
        XCTAssertTrue(firstMention.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["review-mention-\(characterID)"].exists)
        firstMention.tap()
        XCTAssertTrue((characterReview.value as? String)?.contains("@沈无涯") == true)
        try bringCharacterControlIntoView(newCharacter, in: app)
        newCharacter.tap()
        let preview = app.staticTexts["character-review-preview-\(characterID)"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.label.contains("@沈无涯"))
        XCTAssertFalse(characterReview.exists)

        let totalReview = app.textViews["personal-review-input"]
        for _ in 0..<3 where !totalReview.isHittable { app.swipeUp() }
        XCTAssertTrue(totalReview.isHittable)
        totalReview.tap()
        totalReview.typeText("\n@")
        let secondMention = app.buttons["review-mention-ui-fixture-female-lead"]
        XCTAssertTrue(secondMention.waitForExistence(timeout: 5))
        secondMention.tap()
        XCTAssertTrue((totalReview.value as? String)?.contains("@苏沐") == true)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.tabBars.buttons["统计"].tap()
        let rankingEntry = app.buttons["stats-character-rating-ranking"]
        for _ in 0..<4 {
            app.swipeUp()
        }
        XCTAssertTrue(rankingEntry.waitForExistence(timeout: 5))
        rankingEntry.tap()
        let ranking = app.navigationBars["角色评分排行"]
        XCTAssertTrue(ranking.waitForExistence(timeout: 5))

        let identityFilter = app.buttons["character-rating-identity-filter"]
        XCTAssertTrue(identityFilter.waitForExistence(timeout: 5))
        identityFilter.tap()
        app.buttons["女主"].tap()
        let femaleLeadResult = app.buttons["character-rating-result-ui-fixture-series-ui-fixture-female-lead"]
        XCTAssertTrue(femaleLeadResult.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["character-rating-result-ui-fixture-series-ui-fixture-male-lead"].exists)

        femaleLeadResult.tap()
        XCTAssertTrue(app.buttons["copy-series-title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.buttons["书架"].isHittable)
        XCTAssertFalse(app.tabBars.buttons["统计"].isHittable)
        XCTAssertTrue(app.buttons["open-red-fruit-button"].exists)
        let totalReviewInStats = app.textViews["personal-review-input"]
        try bringCharacterControlIntoView(totalReviewInStats, in: app)
        XCTAssertFalse(app.tabBars.buttons["书架"].isHittable)
        XCTAssertFalse(app.tabBars.buttons["统计"].isHittable)
        XCTAssertFalse(app.staticTexts["https://example.com/red-fruit-fixture"].exists)
        XCTAssertFalse(app.staticTexts["https://example.com/red-fruit-fixture/season-1"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(ranking.waitForExistence(timeout: 5))
        XCTAssertTrue(femaleLeadResult.exists)

        XCTAssertTrue(ranking.buttons.firstMatch.isHittable)
        ranking.buttons.firstMatch.tap()
        XCTAssertTrue(rankingEntry.waitForExistence(timeout: 5))

        rankingEntry.tap()
        XCTAssertTrue(ranking.waitForExistence(timeout: 5))
        let leftEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.006, dy: 0.45))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.45))
        leftEdge.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertTrue(rankingEntry.waitForExistence(timeout: 5))
    }

    func testCharacterRowCanBeSwipedLeftToConfirmDeletion() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        let card = app.buttons["series-card-ui-fixture-series"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        let row = app.buttons["character-summary-ui-fixture-male-lead"]
        try bringCharacterControlIntoView(row, in: app)

        let review = app.textViews["character-review-ui-fixture-male-lead"]
        XCTAssertFalse(review.exists)
        row.tap()
        XCTAssertEqual(row.value as? String, "已展开")
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        try bringCharacterControlIntoView(row, in: app)
        row.tap()
        XCTAssertTrue(review.waitForNonExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "已收起")

        let femaleLead = app.buttons["character-summary-ui-fixture-female-lead"]
        try bringCharacterControlIntoView(femaleLead, in: app)
        XCTAssertLessThan(row.frame.midY, femaleLead.frame.midY)
        let femaleAvatar = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 30, dy: femaleLead.frame.midY - app.frame.minY))
        let aboveMale = femaleAvatar.withOffset(CGVector(dx: 0, dy: row.frame.midY - femaleLead.frame.midY - 22))
        femaleAvatar.press(forDuration: 0.6, thenDragTo: aboveMale, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertLessThan(femaleLead.frame.midY, row.frame.midY)

        app.navigationBars.buttons.firstMatch.tap()
        card.tap()
        try bringCharacterControlIntoView(row, in: app)
        XCTAssertLessThan(femaleLead.frame.midY, row.frame.midY)

        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "compact-character-rows"
        attachment.lifetime = .keepAlways
        add(attachment)

        try bringCharacterControlIntoView(row, in: app)
        let action = app.buttons["revealed-delete-character"]
        XCTAssertFalse(action.exists)
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        let end = start.withOffset(CGVector(dx: -130, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end)

        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertTrue(row.exists)
        action.tap()
        let confirm = app.buttons["confirm-delete-character"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["character-summary-ui-fixture-female-lead"].exists)
    }

    private func bringCharacterControlIntoView(_ control: XCUIElement, in app: XCUIApplication) throws {
        let safeTop = app.frame.minY + 105
        let safeBottom = app.frame.maxY - 56
        for _ in 0..<8 {
            if control.exists, control.isHittable,
               control.frame.maxY >= safeTop, control.frame.minY <= safeBottom {
                return
            }
            let scrollUp = control.exists && control.frame.maxY < safeTop
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: scrollUp ? 0.25 : 0.81))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: scrollUp ? 0.81 : 0.25))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        _ = try XCTUnwrap(control.isHittable ? control : nil, "Control is outside the visible detail page")
    }

    func testAppointmentDateSelectionCanBeConfirmedWithoutFollowToggle() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        let card = app.buttons["series-card-ui-fixture-series"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        let dateRow = app.buttons["next-season-date-picker"]
        XCTAssertTrue(dateRow.waitForExistence(timeout: 3))
        dateRow.tap()
        XCTAssertTrue(app.navigationBars["预约下一季"].waitForExistence(timeout: 3))

        let targetDate = upcomingFifthDay()
        let currentComponents = Calendar.current.dateComponents([.year, .month], from: Date())
        let targetComponents = Calendar.current.dateComponents([.year, .month, .day], from: targetDate)
        if currentComponents.year != targetComponents.year || currentComponents.month != targetComponents.month {
            app.buttons["appointment-next-month"].tap()
        }

        let dayIdentifier = String(
            format: "appointment-day-%04d-%02d-%02d",
            targetComponents.year!,
            targetComponents.month!,
            targetComponents.day!
        )
        let targetDay = app.buttons[dayIdentifier]
        XCTAssertTrue(targetDay.waitForExistence(timeout: 3))
        targetDay.tap()
        XCTAssertEqual(targetDay.value as? String, "已选")
        XCTAssertTrue(app.navigationBars["预约下一季"].exists)
        app.buttons["appointment-confirm"].tap()

        XCTAssertFalse(app.navigationBars["预约下一季"].waitForExistence(timeout: 1))
        XCTAssertEqual(dateRow.value as? String, "\(targetComponents.month!)月\(targetComponents.day!)日")
    }

    func testReviewEditorStartsAtFiveLines() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-fixture"]
        app.launch()

        let card = app.buttons["series-card-ui-fixture-series"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        let review = app.textViews["personal-review-input"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(review.frame.height, 100)

        review.tap()
        review.typeText("第一行\n第二行")
        XCTAssertTrue((review.value as? String)?.contains("第一行\n第二行") == true)
    }

    private func upcomingFifthDay() -> Date {
        let calendar = Calendar.current
        let now = Date()
        let currentFifth = calendar.date(
            byAdding: .day,
            value: 4,
            to: calendar.dateInterval(of: .month, for: now)!.start
        )!
        if calendar.component(.day, from: now) <= 5 {
            return currentFifth
        }
        return calendar.date(byAdding: .month, value: 1, to: currentFifth)!
    }
}
