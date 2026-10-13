ENTRY_GUARDS = {
    "-[SGInputManager needRequestCloudCandidate]": "disable cloud request decisions",
    "-[SGInputManager needShowCloudWaiting]": "disable cloud waiting state",
    "-[SGInputManager shouldFetchCloudCandidates:]": "disable cloud request scheduling",
    "-[SGInputManager shouldFetchCloudParam:]": "disable cloud parameter preparation",
    "-[SGPyConversionEngine enableCloudRequest]": "disable cloud independently of stored settings",
    "-[SGPyConversionEngine sg_isNetworkAvailableForCloudDisplay]": "disable cloud network checks",
    "-[SGPyConversionEngine sg_insertManualCloudPlaceholderIfNeeded]": "disable cloud-only candidate placeholder",
    "-[SGPyConversionEngine reportHttpCloudTiming:costMs:]": "disable cloud timing telemetry",
    "-[SGPyConversionEngine reportHttpCloudClientCloudEvent]": "disable cloud telemetry",
    "-[SGCloudInputManager createSessionIfNecessary]": "disable cloud session creation",
    "-[SogouInputController checkSkinStatusBarRecommendUpdate]": "disable skin recommendation checks",
    "-[SogouInputController checkSkinRecommendRequest]": "disable skin recommendation requests",
    "-[SogouInputController verifyPayedAssets]": "disable paid asset authorization checks",
    "-[SogouInputController checkPayedSkinUpdate]": "disable skin update checks",
    "+[SGSkinCheckManager fetchSkinRecommendInfo]": "disable skin recommendations",
    "+[SGSkinCheckManager verifyUserCurrentPayedSkin]": "disable paid skin authorization",
    "+[SGSkinCheckManager verifyUserCurrentPayedCursor]": "disable paid cursor authorization",
    "+[SGSkinCheckManager checkCurrentSkinUpdate]": "disable skin updates",
    "+[SGSkinCheckManager checkTopSopStatusViewRecommend]": "disable shop recommendations",
    "+[SGSkinCheckManager handleSkinDownloadInfoWithSgID:skinID:skinPath:]": "disable skin download scheduling",
    "+[SGSkinCheckManager downloadSaveSkinWithUsrSGID:downloadData:skinIDStr:skinFullPath:]": "disable skin download and installation",
    # The vendor's failed download path returns without invoking this callback.
    "+[SGSkinCheckManager downloadEncryptSkinFileWithUrlString:md5String:savePath:completion:]": "disable skin download; preserve its failure callback behavior",
    "-[SGInputStatusWindowDataManager checkDesktopStatusBarRecommend]": "disable status bar shop recommendations",
    "-[AFNetworkReachabilityManager startMonitoring]": "disable network reachability monitoring",
    "+[_AFURLSessionTaskSwizzling load]": "disable unused network-task notification initialization",
    "-[TabExpInfoLoader initStrategyTimer]": "disable remote experiment refresh timer",
    "-[TabExpInfoLoader reportExpExpose:]": "disable experiment exposure reporting",
    "-[TabBeaconReportMediator startBeaconReport:]": "disable experiment telemetry initialization",
    "+[TabBugly startMonitorCrash]": "disable experiment crash reporting",
}

REMOVED_RESOURCES = {
    "skin_recom_title.tiff", "skin_recom_more.tiff", "skin_recom_more_hover.tiff",
    "skin_recom_more_click.tiff", "skin_recom_use.tiff", "skin_recom_use_hover.tiff",
    "skin_recom_use_click.tiff", "skin_recommend_notify_bg.png",
}

PROTECTED_METHODS = {
    "-[SGPyConversionEngine convertWithHint:]", "-[SGPyConversionEngine selectCandidateAtIndex:]",
    "-[SGPyConversionEngine learnWord]", "-[SGPyConversionEngine learnWordDelaySubmit]",
    "-[SGPyConversionEngine saveUsrDict]", "-[SGPyConversionEngine syncSaveUsrDict]",
    "-[SGInputManager prepareCloudCandidatesOnInput:]", "-[SGInputManager sendParamWithRequestData:]",
    "-[SGInputManager disableCloudRequestAndTimer]", "+[SGSkinCheckManager resetToDefaultSkin]",
    "-[SGCloudInputManager cancelCloudRequest]",
    "-[TabLocalExpInfoLoader fetchStorageExpInfos]", "-[TabExpInfoLoader getCacheAllExpInfos]",
}
