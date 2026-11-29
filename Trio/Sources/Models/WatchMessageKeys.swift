enum WatchMessageKeys {
    // Request/Response Keys
    static let date = "date"
    static let units = "units"
    static let requestWatchUpdate = "requestWatchUpdate"
    static let watchState = "watchState"
    static let acknowledged = "acknowledged"
    static let ackCode = "ackCode"
    static let message = "message"

    // Treatment Keys
    static let bolus = "bolus"
    static let carbs = "carbs"
    static let cancelBolus = "cancelBolus"
    static let bolusCanceled = "bolusCanceled"
    static let bolusProgress = "bolusProgress"
    static let activeBolusAmount = "activeBolusAmount"
    static let deliveredAmount = "deliveredAmount"
    static let bolusProgressTimestamp = "bolusProgressTimestamp"

    // Recommendation Keys
    static let requestBolusRecommendation = "requestBolusRecommendation"
    static let recommendedBolus = "recommendedBolus"

    // Override Keys
    static let cancelOverride = "cancelOverride"
    static let activateOverride = "activateOverride"

    // Temp Target Keys
    static let cancelTempTarget = "cancelTempTarget"
    static let activateTempTarget = "activateTempTarget"

    // Watch State Data Keys
    static let currentGlucose = "currentGlucose"
    static let currentGlucoseColorString = "currentGlucoseColorString"
    static let trend = "trend"
    static let delta = "delta"
    static let iob = "iob"
    static let cob = "cob"
    static let lastLoopTime = "lastLoopTime"
    static let glucoseValues = "glucoseValues"
    static let minYAxisValue = "minYAxisValue"
    static let maxYAxisValue = "maxYAxisValue"
    static let overridePresets = "overridePresets"
    static let tempTargetPresets = "tempTargetPresets"

    // Limits and Settings Keys
    static let maxBolus = "maxBolus"
    static let maxCarbs = "maxCarbs"
    static let maxFat = "maxFat"
    static let maxProtein = "maxProtein"
    static let bolusIncrement = "bolusIncrement"
    static let confirmBolusFaster = "confirmBolusFaster"

    // Notification Actions
    static let snoozeDuration = "snoozeDuration"

    // Forecast
    static let showForecastWatch = "showForecastWatch"
    static let isForecastCone = "isForecastCone"
    static let forecastData = "forecastData"
    static let forecastStartDate = "forecastStartDate"
    static let forecastConeMin = "forecastConeMin"
    static let forecastConeMax = "forecastConeMax"
    static let forecastLines = "forecastLines"

    // Appearance (display only; never read by any command path)
    static let offworldTheme = "offworldTheme"

    // Today's glucose summary for the watch stats page (display only; optional strings)
    static let todayTimeInRange = "todayTimeInRange"
    static let todayAverageGlucose = "todayAverageGlucose"
    static let todayPercentLow = "todayPercentLow"
    static let todayHighestGlucose = "todayHighestGlucose"
    static let todayLowestGlucose = "todayLowestGlucose"

    // Baysyl brief for the watch's Baysyl page (display only). `baysylBrief` holds a dictionary of the keys
    // below; an empty dictionary means "no brief" and clears the page.
    static let baysylBrief = "baysylBrief"
    static let baysylBriefNow = "now"
    static let baysylBriefTests = "tests"
    static let baysylBriefTestTag = "tag"
    static let baysylBriefTestDo = "do"
    static let baysylBriefUpdated = "updated"
    /// Present only while Baysyl is known to be quiet: seconds since 1970 of the Mac's last check-in.
    static let baysylBriefQuietSince = "quiet"
    static let baysylBriefJobs = "jobs"
    static let baysylBriefJobTag = "t"
    static let baysylBriefJobLast = "l"
    static let baysylBriefJobOK = "k"

    // Off-world chart only (display only): the low and high thresholds in the user's units, so the watch
    // chart can draw the same two hairlines as the phone. Sent only while the theme is on.
    static let chartLowGlucose = "chartLowGlucose"
    static let chartHighGlucose = "chartHighGlucose"

    // Watch-face complication (display only). The two keys themselves live in `WatchComplicationStore`
    // (`feedEnabledKey` inside a watch state, `transferKey` for the small background refresh), because the
    // complication extension shares that file and not this one.
}
