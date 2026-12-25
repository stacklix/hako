#!/usr/bin/env bash
# Swift regression tests and type checks shared by local development and CI.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

groups=(
  core
  build-center
  sharing
  global-proxy
  assistant-format
  credentials
  diagnostics
  storage
  random-string
  notifications
  market-usage
  investment
  workshop
  authorization
  stock-trade
  cerno
  console
  applications
  application-order
  compass
  router
  cloud-recovery
  execution-diagnostics
  tokens
  route-tokens
  route-token-ui
  registration
  shortcuts
  secure-storage
  usage
  proxy-removal
  sports
  device-cards
  arcane
  headplane
  logs
  victoria-logs
  mihomo-groups
  mihomo-rules
  mihomo-rule-api
  mihomo-group-api
  mihomo
  mihomo-trends
  qinglong
  ecs
  crypto
)

usage() {
  printf 'Usage: bash scripts/test-swift.sh [all|GROUP|--list]\n'
  printf 'Run on an Apple Silicon Mac with the Xcode toolchain. Default: all.\n'
}

[[ $# -le 1 ]] || { usage >&2; exit 2; }
selection="${1:-all}"
case "$selection" in
  --help|-h) usage; exit 0 ;;
  --list) printf '%s\n' "${groups[@]}"; exit 0 ;;
  all) ;;
  *)
    found=false
    for group in "${groups[@]}"; do
      if [[ "$selection" == "$group" ]]; then found=true; break; fi
    done
    if [[ "$found" != true ]]; then
      printf 'Unknown test group: %s\n' "$selection" >&2
      usage >&2
      exit 2
    fi
    ;;
esac

test_output="$(mktemp -d "${TMPDIR:-/tmp}/hako-swift-tests.XXXXXX")"
trap 'rm -rf "$test_output"' EXIT

# Shared route credential dependencies; Linux runs use the in-memory storage fixture.
route_sources=(
  Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift
  Hako/Shared/Infrastructure/Tokens/HakoPublicConnections.swift
  Hako/Shared/Infrastructure/Tokens/HakoRouteTokens.swift
  Tests/Fixtures/HakoRouteTokenFixture.swift
)
route_storage_sources=(Hako/Shared/Infrastructure/SecureStorage.swift)
if [[ "$(uname -s)" == "Linux" ]]; then route_storage_sources=(); fi

# Optional arrays must expand to zero arguments when unset or empty under nounset.
# Keep each test group in a subshell so expansion errors cannot report success.
run_group() {
  printf '\nRunning Swift tests: %s\n' "$1"
  case "$1" in
    core)
      # Test core application models
      swiftc Hako/App/Updates/AppUpdateRelease.swift Tests/AppUpdateReleaseTests.swift -o "$test_output/hako-app-update-tests"
      "$test_output/hako-app-update-tests"
      swiftc Hako/Shared/Navigation/HakoPinnedPage.swift Tests/HakoPinnedPageTests.swift -o "$test_output/hako-pin-tests"
      "$test_output/hako-pin-tests"
      swiftc Hako/Shared/Navigation/HakoPresentationQueue.swift Tests/HakoPresentationQueueTests.swift -o "$test_output/hako-presentation-queue-tests"
      "$test_output/hako-presentation-queue-tests"
      swiftc Hako/Shared/Navigation/HakoPinDrag.swift Tests/HakoPinDragTests.swift -o "$test_output/hako-pin-drag-tests"
      "$test_output/hako-pin-drag-tests"
      swiftc Hako/Shared/Navigation/HakoPinnedPage.swift Hako/Features/Containers/ArcanePinRoute.swift Tests/ArcanePinRouteTests.swift -o "$test_output/hako-container-pin-tests"
      "$test_output/hako-container-pin-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/HakoServer/HakoServerCompatibility.swift Tests/HakoServerCompatibilityTests.swift -o "$test_output/hako-server-compatibility-tests"
      "$test_output/hako-server-compatibility-tests"
      swiftc Hako/Shared/HakoServer/InvestmentDatabaseVersion.swift Tests/InvestmentDatabaseVersionTests.swift -o "$test_output/hako-database-version-tests"
      "$test_output/hako-database-version-tests"
      swiftc Hako/Shared/Terminal/HakoTerminalDisplay.swift Tests/HakoTerminalClipboardTests.swift -o "$test_output/hako-terminal-clipboard-tests"
      "$test_output/hako-terminal-clipboard-tests"
      ;;
    build-center)
      build_center_sources=(Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/Tokens/HakoPublicConnections.swift Hako/App/Updates/AppUpdateRelease.swift Hako/App/Updates/BuildCenterModels.swift Hako/App/Updates/LocalBuildStatus.swift Hako/App/Updates/BuildStatus.swift Hako/App/Updates/BuildCenterClient.swift)
      swiftc "${build_center_sources[@]}" Tests/Fixtures/BuildCenterTransportFixture.swift Tests/BuildCenterTests.swift -o "$test_output/hako-build-center-tests"
      "$test_output/hako-build-center-tests"
      ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
      ios_resource_flags=()
      if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
      swiftc ShareShared/HakoHTTPUserAgent.swift -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" "${build_center_sources[@]}" Hako/Shared/Infrastructure/CloudPreferenceState.swift Hako/App/Updates/BuildCenterStore.swift Hako/Shared/UI/HakoStyle.swift Hako/App/Settings/SettingsView.swift Hako/App/Network/UserAgentSettingsView.swift Hako/Shared/Infrastructure/HakoClipboard.swift Hako/Features/CodeWorkshop/WorkshopBrowserLink.swift Hako/Features/CodeWorkshop/WorkshopBrowserView.swift Hako/Shared/UI/SettingsSheet.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoDeleteConfirmation.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/Shared/UI/HakoReorderRow.swift Hako/App/Updates/BuildCenterView.swift Hako/App/Updates/BuildCenterApplicationView.swift Hako/App/Updates/BuildCenterManagementView.swift Tests/Fixtures/BuildCenterTransportFixture.swift Tests/Fixtures/BuildCenterHostContracts.swift Tests/Fixtures/BuildCenterSettingsContracts.swift
      ;;
    sharing)
      swiftc ShareShared/HakoShareInbox.swift ShareShared/HakoShareDelivery.swift Tests/HakoShareInboxTests.swift -o "$test_output/hako-share-inbox-tests"
      "$test_output/hako-share-inbox-tests"
      swiftc Hako/Shared/Infrastructure/AssistantComposerDraft.swift Hako/Shared/Infrastructure/AssistantConversationFiles.swift Hako/Shared/Infrastructure/AssistantConversationHistory.swift Tests/AssistantConversationHistoryTests.swift -o "$test_output/hako-share-history-tests"
      "$test_output/hako-share-history-tests"
      swiftc ShareShared/HakoShareInbox.swift ShareShared/HakoShareDelivery.swift ShareShared/HakoShareAssistantJob.swift Hako/Features/Investment/InvestmentShareRequest.swift Tests/InvestmentShareRequestTests.swift -o "$test_output/hako-investment-share-request-tests"
      "$test_output/hako-investment-share-request-tests"
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        share_sources=(ShareShared/InvestmentAgentHarness.swift ShareShared/HakoShareAssistantJob.swift ShareShared/HakoShareAssistantTransfer.swift ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/LanguageModel.swift Hako/Shared/Infrastructure/LanguageModelStreaming.swift Hako/Shared/Infrastructure/LanguageModelPresets.swift Hako/Shared/Infrastructure/LanguageModelAPIErrors.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/Shared/UI/SettingsSheet.swift ShareShared/HakoShareDelivery.swift ShareShared/HakoShareImageEncoder.swift ShareShared/HakoShareInbox.swift ShareShared/HakoShareKeychain.swift ShareShared/WorkshopPairing.swift ShareShared/HakoShareWorkshopClient.swift ShareExtension/HakoIncomingImages.swift ShareExtension/ShareComposer.swift ShareExtension/ShareHTTPTransport.swift ShareExtension/ShareInvestmentAssistant.swift ShareExtension/ShareViewController.swift)
        swiftc -Xfrontend -enable-cross-import-overlays -swift-version 5 -typecheck -application-extension -D HAKO_SHARE_EXTENSION -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" "${share_sources[@]}"
        # The app has a separate conditional path that publishes model changes
        # through the MainActor-isolated bridge; extension-only checks miss it.
        swiftc ShareShared/HakoHTTPUserAgent.swift -Xfrontend -enable-cross-import-overlays -swift-version 5 -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/Infrastructure/LanguageModel.swift Hako/Shared/Infrastructure/LanguageModelStreaming.swift Hako/Shared/Infrastructure/LanguageModelPresets.swift Hako/Shared/Infrastructure/LanguageModelAPIErrors.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift ShareShared/HakoShareInbox.swift ShareShared/HakoShareDelivery.swift ShareShared/HakoShareKeychain.swift Hako/App/Sharing/HakoShareBridge.swift Tests/Fixtures/HakoShareBridgeHostContracts.swift
      fi
      ;;
    global-proxy)
      # Test global proxy routing and traffic accounting
      swiftc ProxyActivityShared/ProxyActivityState.swift GlobalProxyShared/ProxyConfiguration.swift GlobalProxyShared/ProxyConnectivityConfiguration.swift GlobalProxyShared/ProxyConnectivityBatch.swift GlobalProxyShared/ProxyBypassRules.swift GlobalProxyShared/ProxyIPv6Availability.swift GlobalProxyShared/ProxyCandidateSequence.swift GlobalProxyShared/ProxyNetworkStartupWait.swift GlobalProxyShared/ProxyTraffic.swift Tests/GlobalProxyTests.swift -o "$test_output/hako-global-proxy-tests"
      "$test_output/hako-global-proxy-tests"
      swiftc -swift-version 5 GlobalProxyShared/ProxyConfiguration.swift GlobalProxyShared/ProxyConnectivityConfiguration.swift GlobalProxyShared/ProxyBypassRules.swift GlobalProxyShared/ProxyConnectivityBatch.swift Tests/ProxyConnectivityBatchTests.swift -o "$test_output/hako-proxy-connectivity-batch-tests"
      "$test_output/hako-proxy-connectivity-batch-tests"
      swiftc -swift-version 5 ProxyActivityShared/ProxyActivityState.swift ProxyActivityShared/ProxyActivityPublisher.swift Tests/ProxyActivityTests.swift -o "$test_output/hako-proxy-activity-tests"
      "$test_output/hako-proxy-activity-tests"
      swiftc -swift-version 5 PacketTunnel/ProxyCoreLifecycle.swift Tests/ProxyCoreLifecycleTests.swift -o "$test_output/hako-proxy-core-lifecycle-tests"
      "$test_output/hako-proxy-core-lifecycle-tests"
      proxy_crypto_flags=()
      if [[ "$(uname -s)" == Linux ]]; then
        proxy_crypto_flags+=(-I Tests/ProxyProtocolSupport)
        if [[ -n "${HAKO_PROXY_OPENSSL_ROOT:-}" ]]; then
          proxy_crypto_flags+=(-Xcc "-I$HAKO_PROXY_OPENSSL_ROOT/usr/include" -Xcc "-I$HAKO_PROXY_OPENSSL_ROOT/usr/include/x86_64-linux-gnu" -L "$HAKO_PROXY_OPENSSL_ROOT/usr/lib/x86_64-linux-gnu")
        fi
      fi
      swiftc ${proxy_crypto_flags[@]+"${proxy_crypto_flags[@]}"} GlobalProxyShared/ProxyConfiguration.swift GlobalProxyShared/ProxyConnectivityConfiguration.swift GlobalProxyShared/ProxyConnectivityBatch.swift GlobalProxyShared/ProxyBypassRules.swift ProxyTransportShared/ProxyProtocolCrypto.swift ProxyTransportShared/ProxyProtocolWire.swift Tests/ProxyProtocolTests.swift -o "$test_output/hako-proxy-protocol-tests"
      "$test_output/hako-proxy-protocol-tests"
      if [[ "$(uname -s)" == Darwin || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -swift-version 5 -typecheck -application-extension -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" GlobalProxyShared/ProxyConfiguration.swift GlobalProxyShared/ProxyConnectivityConfiguration.swift GlobalProxyShared/ProxyConnectivityBatch.swift GlobalProxyShared/ProxyBypassRules.swift GlobalProxyShared/ProxyIPv6Availability.swift GlobalProxyShared/ProxyCandidateSequence.swift GlobalProxyShared/ProxyNetworkStartupWait.swift GlobalProxyShared/ProxyTraffic.swift GlobalProxyShared/ProxySharedStore.swift ProxyActivityShared/ProxyActivityState.swift ProxyActivityShared/ProxyActivityPublisher.swift ProxyActivityShared/ProxyActivityUpdates.swift ProxyTransportShared/ProxyProtocolCrypto.swift ProxyTransportShared/ProxyProtocolWire.swift ProxyTransportShared/ProxyProtocolRelay.swift ProxyTransportShared/ProxyEndpointProbe.swift ProxyTransportShared/ProxyHTTPSConnectivityCheck.swift ProxyTransportShared/ProxyConnectivityProbe.swift PacketTunnel/ProxyCoreLifecycle.swift PacketTunnel/PacketTunnelProvider.swift Tests/Fixtures/ProxyPacketBridgeContract.swift
        swiftc -Xfrontend -enable-cross-import-overlays -swift-version 5 -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" GlobalProxyShared/ProxyConfiguration.swift GlobalProxyShared/ProxyConnectivityConfiguration.swift GlobalProxyShared/ProxyConnectivityBatch.swift GlobalProxyShared/ProxyBypassRules.swift GlobalProxyShared/ProxyIPv6Availability.swift GlobalProxyShared/ProxyCandidateSequence.swift GlobalProxyShared/ProxyNetworkStartupWait.swift GlobalProxyShared/ProxyTraffic.swift GlobalProxyShared/ProxySharedStore.swift ProxyActivityShared/ProxyActivityState.swift ProxyActivityShared/ProxyActivityPublisher.swift ProxyActivityShared/ProxyActivityUpdates.swift Hako/Features/GlobalProxy/GlobalProxyLiveActivity.swift ProxyActivityIntents/StopGlobalProxyIntent.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/Shared/UI/HakoReorderRow.swift Hako/Shared/UI/SettingsSheet.swift ProxyTransportShared/ProxyProtocolCrypto.swift ProxyTransportShared/ProxyProtocolWire.swift ProxyTransportShared/ProxyProtocolRelay.swift ProxyTransportShared/ProxyEndpointProbe.swift ProxyTransportShared/ProxyHTTPSConnectivityCheck.swift ProxyTransportShared/ProxyConnectivityProbe.swift Hako/Features/GlobalProxy/GlobalProxyStore.swift Hako/Features/GlobalProxy/GlobalProxyTestStore.swift Hako/Features/GlobalProxy/GlobalProxyTestView.swift Hako/Features/GlobalProxy/GlobalProxySettingsView.swift Hako/Features/GlobalProxy/GlobalProxyBypassView.swift Hako/Features/GlobalProxy/GlobalProxyClientEditor.swift Hako/Features/GlobalProxy/GlobalProxyView.swift Hako/Features/GlobalProxy/GlobalProxyTrafficView.swift Tests/Fixtures/GlobalProxyHostContracts.swift
        swiftc -Xfrontend -enable-cross-import-overlays -swift-version 5 -typecheck -application-extension -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" ProxyActivityShared/ProxyActivityState.swift ProxyActivityShared/ProxyActivityPublisher.swift ProxyActivityShared/ProxyActivityUpdates.swift ProxyActivityIntents/StopGlobalProxyIntent.swift ProxyActivityWidget/ProxyActivityWidget.swift
      fi
      ;;
    assistant-format)
      # Test shared assistant reply formatting
      swiftc Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Tests/AssistantRenderingTests.swift -o "$test_output/hako-assistant-rendering-tests"
      "$test_output/hako-assistant-rendering-tests"
      swiftc Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Hako/Shared/UI/AssistantReplyChoices.swift Tests/AssistantReplyChoicesTests.swift -o "$test_output/hako-assistant-choice-tests"
      "$test_output/hako-assistant-choice-tests"
      ;;
    credentials)
      # Test secure credential masking and editing
      swiftc Hako/Shared/UI/HakoSecureTextBuffer.swift Tests/HakoSecureTextBufferTests.swift -o "$test_output/hako-secure-text-tests"
      "$test_output/hako-secure-text-tests"
      swiftc Hako/Shared/Infrastructure/HakoConnectionHeader.swift Tests/HakoConnectionHeaderTests.swift -o "$test_output/hako-connection-header-tests"
      "$test_output/hako-connection-header-tests"
      ;;
    diagnostics)
      # Test local hang monitoring and independent diagnostic storage
      swiftc Hako/Shared/Infrastructure/Logging/HakoHangMonitorState.swift Tests/HakoHangMonitorTests.swift -o "$test_output/hako-hang-monitor-tests"
      "$test_output/hako-hang-monitor-tests"
      swiftc Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/Logging/HakoDiagnosticStore.swift Tests/HakoDiagnosticStoreTests.swift -o "$test_output/hako-diagnostic-store-tests"
      "$test_output/hako-diagnostic-store-tests"
      ;;
    storage)
      swiftc Hako/Shared/Infrastructure/HakoStorageInspection.swift Tests/HakoStorageInspectionTests.swift -o "$test_output/hako-storage-tests"
      "$test_output/hako-storage-tests"
      ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
      ios_resource_flags=()
      if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
      swiftc -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/Infrastructure/HakoStorageInspection.swift Hako/App/Settings/HakoStorageView.swift Tests/Fixtures/HakoStorageUIContracts.swift
      ;;
    random-string)
      # Test random string generation
      swiftc Hako/Features/HandyTools/RandomStringGenerator.swift Hako/Features/HandyTools/RandomStringPunctuationLibrary.swift Tests/RandomStringGeneratorTests.swift -o "$test_output/hako-random-string-tests"
      "$test_output/hako-random-string-tests"
      # RSA key containers run on all hosts. SecKey operations also run on Apple hosts.
      swiftc Hako/Features/HandyTools/RSAKeyEncoding.swift Tests/RSAKeyEncodingTests.swift -o "$test_output/hako-rsa-encoding"
      "$test_output/hako-rsa-encoding"
      rsa_sources=(Hako/Features/HandyTools/RSAKeyEncoding.swift Hako/Features/HandyTools/RSAKeyGenerator.swift Tests/RSAKeyGeneratorTests.swift)
      if [[ "$(uname -s)" == "Darwin" ]]; then
        swiftc "${rsa_sources[@]}" -o "$test_output/hako-rsa-generator"
        "$test_output/hako-rsa-generator"
      fi
      ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
      ios_resource_flags=()
      if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
      swiftc -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" "${rsa_sources[@]}" Hako/Features/HandyTools/HandyToolsRSAView.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoSecureTextBuffer.swift Hako/Shared/UI/HakoSecureTextEditor.swift Hako/Shared/UI/HakoClipboardCopyButton.swift Hako/Shared/Infrastructure/HakoClipboard.swift
      # QR payload validation runs everywhere; Apple hosts decode the exported PNG with Vision.
      qr_sources=(Hako/Features/HandyTools/QRCodePayload.swift Hako/Features/HandyTools/QRCodeGenerator.swift)
      swiftc Hako/Features/HandyTools/QRCodePayload.swift Tests/QRCodePayloadTests.swift -o "$test_output/hako-qr-payload"
      "$test_output/hako-qr-payload"
      if [[ "$(uname -s)" == "Darwin" ]]; then
        swiftc "${qr_sources[@]}" Tests/QRCodeImageTests.swift -o "$test_output/hako-qr-image"
        "$test_output/hako-qr-image"
      fi
      swiftc -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" "${qr_sources[@]}" Tests/QRCodeImageTests.swift
      swiftc -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" "${qr_sources[@]}" Hako/Features/HandyTools/HandyToolsQRCodeView.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift
      ;;
    notifications)
      # Test notification management models and validation
      swiftc Hako/Features/NotificationManagement/NotificationModels.swift Tests/NotificationManagementTests.swift -o "$test_output/hako-notification-management-tests"
      "$test_output/hako-notification-management-tests"
      swiftc Hako/App/Updates/HakoPushDeviceRegistration.swift Tests/HakoPushDeviceRegistrationTests.swift -o "$test_output/hako-push-registration-tests"
      "$test_output/hako-push-registration-tests"
      swiftc Hako/Shared/HakoServer/RemoteNotificationPolicy.swift Tests/RemoteNotificationPolicyTests.swift -o "$test_output/hako-remote-notification-policy-tests"
      "$test_output/hako-remote-notification-policy-tests"
      ;;
    market-usage)
      # Test persisted market API request usage
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Investment/InvestmentChannelCatalog.swift Tests/MarketAPIUsageTests.swift -o "$test_output/hako-market-api-usage-tests"
      "$test_output/hako-market-api-usage-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Tests/MarketAPIRequestGateTests.swift -o "$test_output/hako-market-api-gate-tests"
      "$test_output/hako-market-api-gate-tests"
      swiftc Hako/Features/Investment/InvestmentQuoteBatch.swift Tests/InvestmentQuoteBatchTests.swift -o "$test_output/hako-investment-quote-batch-tests"
      "$test_output/hako-investment-quote-batch-tests"
      swiftc Hako/Features/Investment/InvestmentRefreshCoordinator.swift Tests/InvestmentRefreshCoordinatorTests.swift -o "$test_output/hako-investment-refresh-coordinator-tests"
      "$test_output/hako-investment-refresh-coordinator-tests"
      ;;
    investment)
      swiftc Hako/Shared/Infrastructure/EquityPrices.swift Tests/EquityPricesTests.swift -o "$test_output/hako-equity-prices-tests"
      "$test_output/hako-equity-prices-tests"
      swiftc Hako/Features/InvestmentReference/InvestmentReferenceData.swift Hako/Features/InvestmentReference/InvestmentReferenceCalendar.swift Tests/InvestmentReferenceTests.swift -o "$test_output/hako-investment-reference-tests"
      "$test_output/hako-investment-reference-tests"
      swiftc Hako/Features/InvestmentReference/InvestmentReferenceData.swift Hako/Features/InvestmentReference/InvestmentReferenceCalendar.swift Hako/Features/InvestmentReference/FinanceMonitorModels.swift Tests/FinanceMonitorTests.swift -o "$test_output/hako-finance-monitor-tests"
      "$test_output/hako-finance-monitor-tests"
      finance_data_sources=(Hako/Features/InvestmentReference/FinanceDataAPI.swift Hako/Features/InvestmentReference/FinanceDataTools.swift Hako/Shared/Infrastructure/AssistantContext.swift Hako/Shared/Infrastructure/AssistantSkills.swift Hako/Shared/Infrastructure/AssistantHarness.swift Hako/Shared/Infrastructure/AssistantChat.swift Hako/Features/InvestmentReference/FinanceDataAssistantModels.swift)
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/Infrastructure/AssistantToolCall.swift Hako/Shared/Infrastructure/AssistantStream.swift Hako/Shared/Infrastructure/AssistantComposerDraft.swift Hako/Shared/Infrastructure/AssistantConversationFiles.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/LanguageModel.swift Hako/Shared/Infrastructure/LanguageModelStreaming.swift Hako/Shared/Infrastructure/LanguageModelPresets.swift Hako/Shared/Infrastructure/LanguageModelAPIErrors.swift Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Hako/Features/InvestmentReference/InvestmentReferenceData.swift Hako/Features/InvestmentReference/InvestmentReferenceCalendar.swift Hako/Shared/Infrastructure/EquityPrices.swift "${finance_data_sources[@]}" Tests/FinanceDataAssistantTests.swift -o "$test_output/hako-finance-data-tests"
      "$test_output/hako-finance-data-tests"
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc ShareShared/HakoHTTPUserAgent.swift -Xfrontend -enable-cross-import-overlays -swift-version 5 -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/InvestmentTrendMenu.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/SettingsSheet.swift Hako/Shared/UI/HakoChartInteraction.swift Hako/Features/InvestmentReference/InvestmentReferenceData.swift Hako/Features/InvestmentReference/InvestmentReferenceCalendar.swift Hako/Shared/Infrastructure/EquityPrices.swift Hako/Shared/Infrastructure/LongbridgeRequest.swift Hako/Shared/Infrastructure/EquityProviders.swift Hako/Features/InvestmentReference/EquityQuotes.swift Hako/Features/InvestmentReference/InvestmentReferenceStore.swift Hako/Shared/UI/HakoReorderRow.swift Hako/Features/InvestmentReference/ReferenceWatchTagViews.swift Hako/Features/InvestmentReference/InvestmentReferenceComponents.swift Hako/Features/InvestmentReference/InvestmentReferenceView.swift Hako/Features/InvestmentReference/FinanceMonitorModels.swift Hako/Features/InvestmentReference/FinanceMonitorStore.swift Hako/Features/InvestmentReference/FinanceMonitorView.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/AssistantToolCall.swift Hako/Shared/Infrastructure/AssistantStream.swift Hako/Shared/Infrastructure/AssistantComposerDraft.swift Hako/Shared/Infrastructure/AssistantConversationFiles.swift Hako/Shared/Infrastructure/AssistantConversationHistory.swift Hako/Shared/Infrastructure/AssistantHistoryMessage.swift Hako/Shared/Infrastructure/LanguageModel.swift Hako/Shared/Infrastructure/LanguageModelStreaming.swift Hako/Shared/Infrastructure/LanguageModelPresets.swift Hako/Shared/Infrastructure/LanguageModelAPIErrors.swift Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Hako/Shared/UI/AssistantMessageViews.swift Hako/Shared/UI/AssistantReplyView.swift Hako/Shared/UI/AssistantReplyChoices.swift Hako/Shared/UI/AssistantTableLayout.swift Hako/Shared/UI/AssistantPreviewTabs.swift Hako/Shared/UI/AssistantConfirmedPreview.swift Hako/Shared/UI/AssistantToolViews.swift Hako/Shared/UI/AssistantHistorySheet.swift Hako/Shared/UI/AssistantPhotoPreview.swift Hako/Shared/UI/ConversationScrollFollowing.swift Hako/Shared/UI/HakoDeleteConfirmation.swift Hako/Features/InvestmentReference/FinanceDataAPI.swift Hako/Features/InvestmentReference/FinanceDataTools.swift Hako/Shared/Infrastructure/AssistantContext.swift Hako/Shared/Infrastructure/AssistantSkills.swift Hako/Shared/Infrastructure/AssistantHarness.swift Hako/Shared/Infrastructure/AssistantChat.swift Hako/Features/InvestmentReference/FinanceDataAssistantModels.swift Hako/Features/InvestmentReference/FinanceDataQueryContext.swift Hako/Features/InvestmentReference/FinanceMarketDataService.swift Hako/Features/InvestmentReference/FinanceDataAssistant.swift Hako/Features/InvestmentReference/FinanceDataAssistantView.swift Tests/Fixtures/InvestmentReferenceUIContracts.swift
      fi
      # Test investment assistant proposals and model protocols
      investment_storage_sources=(Hako/Shared/Infrastructure/SecureStorage.swift)
      if [[ "$(uname -s)" == "Linux" ]]; then investment_storage_sources=("${route_sources[@]}"); fi
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Tests/InvestmentBookTests.swift -o "$test_output/hako-investment-book-tests"
      "$test_output/hako-investment-book-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentWriteValidation.swift Hako/Features/Investment/InvestmentPresentation.swift Hako/Features/Investment/InvestmentPriceHistory.swift Hako/Features/Investment/InvestmentDiskCache.swift Tests/InvestmentPresentationTests.swift -o "$test_output/hako-investment-presentation-tests"
      "$test_output/hako-investment-presentation-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentWriteValidation.swift Hako/Features/Investment/InvestmentPresentation.swift Hako/Features/Investment/InvestmentFlow.swift Hako/Features/Investment/InvestmentExpenses.swift Hako/Features/Investment/ExpenseCalculator.swift Tests/InvestmentFlowTests.swift -o "$test_output/hako-investment-flow-tests"
      "$test_output/hako-investment-flow-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentWriteValidation.swift Hako/Features/Investment/InvestmentPresentation.swift Tests/InvestmentSnapshotBatchTests.swift -o "$test_output/hako-investment-snapshot-batch-tests"
      "$test_output/hako-investment-snapshot-batch-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentProfitCalendarData.swift Tests/InvestmentProfitCalendarTests.swift -o "$test_output/hako-investment-profit-calendar-tests"
      "$test_output/hako-investment-profit-calendar-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentPriceHistory.swift Hako/Features/Investment/InvestmentPerformance.swift Hako/Features/Investment/InvestmentBenchmark.swift Hako/Features/Investment/InvestmentPresentation.swift Hako/Features/Investment/InvestmentWriteValidation.swift Tests/InvestmentPerformanceTests.swift -o "$test_output/hako-investment-performance-tests"
      "$test_output/hako-investment-performance-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentPresentation.swift Hako/Features/Investment/InvestmentWriteValidation.swift Hako/Features/Investment/InvestmentPriceHistory.swift Hako/Features/Investment/InvestmentPerformance.swift Hako/Features/Investment/InvestmentProfitCalendarData.swift Tests/InvestmentCostAdjustmentTests.swift -o "$test_output/hako-investment-cost-adjustment-tests"
      "$test_output/hako-investment-cost-adjustment-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentPresentation.swift Hako/Features/Investment/InvestmentWriteValidation.swift Hako/Features/Investment/InvestmentPriceHistory.swift Hako/Features/Investment/InvestmentPerformance.swift Hako/Features/Investment/InvestmentProfitCalendarData.swift Tests/InvestmentClosingPriceTests.swift -o "$test_output/hako-investment-closing-price-tests"
      "$test_output/hako-investment-closing-price-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentPriceHistory.swift Hako/Features/Investment/InvestmentDiskCache.swift Tests/InvestmentDiskCacheTests.swift -o "$test_output/hako-investment-cache-tests"
      "$test_output/hako-investment-cache-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentPriceHistory.swift Tests/InvestmentPriceHistoryTests.swift -o "$test_output/hako-investment-price-tests"
      "$test_output/hako-investment-price-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Tests/InvestmentHoldingDetailTests.swift -o "$test_output/hako-investment-holding-detail-tests"
      "$test_output/hako-investment-holding-detail-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/AssistantToolCall.swift Hako/Shared/Infrastructure/AssistantStream.swift Hako/Shared/Infrastructure/AssistantComposerDraft.swift Hako/Shared/Infrastructure/AssistantConversationFiles.swift "${investment_storage_sources[@]}" Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/LanguageModel.swift Hako/Shared/Infrastructure/LanguageModelImages.swift Hako/Shared/Infrastructure/LanguageModelStreaming.swift Hako/Shared/Infrastructure/LanguageModelPresets.swift Hako/Shared/Infrastructure/LanguageModelAPIErrors.swift Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentAgentActions.swift Hako/Features/Investment/InvestmentAgentForm.swift Hako/Features/Investment/InvestmentEntryEditing.swift Hako/Features/Investment/InvestmentAgentProposal.swift Hako/Features/Investment/InvestmentExpenses.swift Hako/Features/Investment/ExpenseAgentPlan.swift Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Hako/Features/Investment/InvestmentAgentToolCall.swift ShareShared/InvestmentAgentHarness.swift Hako/Shared/Infrastructure/AssistantContext.swift Hako/Shared/Infrastructure/AssistantSkills.swift Hako/Shared/Infrastructure/AssistantHarness.swift Hako/Shared/Infrastructure/AssistantChat.swift Hako/Features/Investment/InvestmentAgentContext.swift Hako/Features/Investment/InvestmentAgentConversation.swift Hako/Features/Investment/InvestmentAgentTools.swift Tests/AssistantFileAssertions.swift Tests/InvestmentAgentTests.swift Hako/Shared/UI/AssistantConfirmedPreview.swift Tests/LanguageModelPresetAssertions.swift -o "$test_output/hako-investment-agent-tests"
      "$test_output/hako-investment-agent-tests"
      swiftc Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Hako/Shared/UI/AssistantConfirmedPreview.swift Tests/AssistantConfirmedPreviewTests.swift -o "$test_output/hako-confirmed-preview-tests"
      "$test_output/hako-confirmed-preview-tests"
      swiftc Tests/InvestmentClosingPriceFixtures.swift Tests/InvestmentClosingPriceStateFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentServerRecords.swift Hako/Features/Investment/InvestmentWriteValidation.swift Tests/InvestmentWriteValidationTests.swift -o "$test_output/hako-investment-write-validation-tests"
      "$test_output/hako-investment-write-validation-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Tests/InvestmentClosingPriceFixtures.swift Hako/Features/Investment/InvestmentBook.swift Hako/Features/Investment/InvestmentBalanceBook.swift Hako/Features/Investment/InvestmentSnapshots.swift Hako/Features/Investment/InvestmentPerformance.swift Hako/Features/Investment/InvestmentBenchmark.swift Hako/Features/Investment/InvestmentBenchmarkCache.swift Hako/Features/Investment/InvestmentMarketData.swift Hako/Features/Investment/InvestmentEastmoneyMarketData.swift Hako/Features/Investment/InvestmentCryptoMarketData.swift Tests/InvestmentEastmoneyTests.swift Tests/InvestmentMarketDataTests.swift -o "$test_output/hako-investment-market-tests"
      "$test_output/hako-investment-market-tests"
      ;;
    workshop)
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopTakeoverModels.swift Hako/Features/CodeWorkshop/WorkshopTakeover.swift Tests/Fixtures/WorkshopTakeoverUIContracts.swift
        swiftc -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopWorktrees.swift Tests/Fixtures/WorkshopWorktreeUIContracts.swift
        swiftc -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/SettingsSheet.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopDraft.swift Hako/Features/CodeWorkshop/WorkshopPhotoAnnotation.swift Hako/Features/CodeWorkshop/WorkshopPhotoPreview.swift Tests/WorkshopPhotoAnnotationTests.swift
        swiftc -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/UI/HakoStyle.swift Hako/Shared/Infrastructure/HakoClipboard.swift Hako/Features/CodeWorkshop/WorkshopMessage.swift Hako/Features/CodeWorkshop/WorkshopBrowserLink.swift Hako/Features/CodeWorkshop/WorkshopFileModels.swift Hako/Features/CodeWorkshop/WorkshopSelectableProse.swift Tests/WorkshopSelectableProseTests.swift
      fi
      # Test code workshop request identity and message rendering
      swiftc Hako/Shared/Network/NetworkSSIDCache.swift Tests/NetworkSSIDCacheTests.swift -o "$test_output/hako-network-ssid-cache-tests"
      "$test_output/hako-network-ssid-cache-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopFileModels.swift Tests/WorkshopFileTests.swift -o "$test_output/hako-workshop-file-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopProjectImageDisk.swift Tests/WorkshopProjectImageDiskTests.swift -o "$test_output/hako-workshop-project-image-disk-tests"
      "$test_output/hako-workshop-project-image-disk-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopDraft.swift Hako/Features/CodeWorkshop/WorkshopTranscript.swift Hako/Features/CodeWorkshop/WorkshopMessage.swift Hako/Features/CodeWorkshop/WorkshopFileModels.swift Hako/Features/CodeWorkshop/WorkshopProjectImageDisk.swift Hako/Features/CodeWorkshop/WorkshopArchivedImageCleanup.swift Tests/WorkshopArchiveCacheTests.swift -o "$test_output/hako-workshop-archive-cache-tests"
      "$test_output/hako-workshop-archive-cache-tests"
      "$test_output/hako-workshop-file-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/UI/AssistantMarkdown.swift Hako/Features/CodeWorkshop/WorkshopMessage.swift Hako/Features/CodeWorkshop/WorkshopMarkdownPreview.swift Tests/WorkshopMarkdownPreviewTests.swift -o "$test_output/hako-workshop-markdown-preview-tests"
      "$test_output/hako-workshop-markdown-preview-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopBrowserLink.swift Tests/WorkshopBrowserTests.swift -o "$test_output/hako-workshop-browser-tests"
      "$test_output/hako-workshop-browser-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopQuickPrompts.swift Tests/WorkshopQuickPromptTests.swift -o "$test_output/hako-workshop-prompt-tests"
      "$test_output/hako-workshop-prompt-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopModels.swift Tests/WorkshopModelTests.swift -o "$test_output/hako-workshop-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopModels.swift Tests/WorkshopSidechatTests.swift -o "$test_output/hako-workshop-sidechat-tests"
      "$test_output/hako-workshop-sidechat-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopCollaborationModels.swift Hako/Features/CodeWorkshop/WorkshopDiagramDocument.swift Tests/WorkshopCollaborationTests.swift -o "$test_output/hako-workshop-collaboration-tests"
      "$test_output/hako-workshop-collaboration-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopQuota.swift Tests/WorkshopQuotaTests.swift -o "$test_output/hako-workshop-quota-tests"
      "$test_output/hako-workshop-quota-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopMessage.swift Tests/WorkshopMessageTests.swift -o "$test_output/hako-workshop-message-tests"
      "$test_output/hako-workshop-message-tests"
      "$test_output/hako-workshop-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopDraft.swift Tests/WorkshopDraftTests.swift -o "$test_output/hako-workshop-draft-tests"
      "$test_output/hako-workshop-draft-tests"
      swiftc Hako/Shared/Infrastructure/AssistantComposerDraft.swift Hako/Shared/Infrastructure/AssistantConversationFiles.swift Hako/Shared/Infrastructure/AssistantConversationHistory.swift Tests/AssistantConversationHistoryTests.swift -o "$test_output/hako-assistant-history-tests"
      "$test_output/hako-assistant-history-tests"
      swiftc Hako/Shared/UI/ConversationScrollFollowing.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopTranscript.swift Tests/WorkshopTranscriptTests.swift -o "$test_output/hako-workshop-transcript-tests"
      "$test_output/hako-workshop-transcript-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopMessage.swift Hako/Features/CodeWorkshop/WorkshopTranscript.swift Hako/Features/CodeWorkshop/WorkshopTranscriptRenderer.swift Hako/Features/CodeWorkshop/WorkshopPersistence.swift Tests/WorkshopPerformanceTests.swift -o "$test_output/hako-workshop-performance-tests"
      "$test_output/hako-workshop-performance-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopPersistence.swift Hako/Features/CodeWorkshop/WorkshopRestoration.swift Tests/WorkshopRestorationTests.swift -o "$test_output/hako-workshop-restoration-tests"
      "$test_output/hako-workshop-restoration-tests"
      swiftc Hako/Features/CodeWorkshop/WorkshopSynchronization.swift Tests/WorkshopSynchronizationTests.swift -o "$test_output/hako-workshop-sync-tests"
      "$test_output/hako-workshop-sync-tests"
      swiftc "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/Network/LocalNetworkEndpoint.swift Hako/Shared/Network/AppNetworkConfigurationStore.swift Hako/Features/CodeWorkshop/WorkshopNetworkConfiguration.swift Hako/Features/CodeWorkshop/WorkshopLegacyMigration.swift Tests/LocalNetworkTests.swift -o "$test_output/hako-local-network-tests"
      "$test_output/hako-local-network-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Network/LocalNetworkEndpoint.swift Hako/Features/CodeWorkshop/WorkshopNetworkConfiguration.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopHTTPFiles.swift Tests/WorkshopHTTPFilesTests.swift -o "$test_output/hako-workshop-http-tests"
      "$test_output/hako-workshop-http-tests"
      swiftc Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/CodeWorkshop/WorkshopRequestSocket.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopEventStream.swift Tests/WorkshopEventStreamTests.swift -o "$test_output/hako-workshop-push-tests"
      "$test_output/hako-workshop-push-tests"
      swiftc Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/CodeWorkshop/WorkshopDiagnosticOutbox.swift Hako/Features/CodeWorkshop/WorkshopRequestSocket.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Tests/WorkshopRequestSocketTests.swift -o "$test_output/hako-workshop-socket-tests"
      "$test_output/hako-workshop-socket-tests"
      swiftc -D AGENT_SOCKET_TESTS Hako/Shared/HakoServer/ServerJSON.swift Hako/Features/DeviceManagement/AgentRequestSocket.swift Tests/AgentRequestSocketTests.swift -o "$test_output/hako-agent-socket-tests"
      "$test_output/hako-agent-socket-tests"
      ;;
    authorization)
      # Test native application authorization
      swiftc ShareShared/HakoHTTPUserAgent.swift -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/HakoServer/AuthenticatedServerAccess.swift Hako/Shared/HakoServer/ConsoleSecurity.swift Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Hako/Shared/HakoServer/ConsoleSessionRestoration.swift Hako/Shared/HakoServer/HakoServerCompatibility.swift Hako/Shared/HakoServer/ConsoleClient.swift Hako/Shared/HakoServer/NativeApplicationAuthorization.swift Tests/NativeApplicationAuthorizationTests.swift -o "$test_output/hako-native-application-auth-tests"
      "$test_output/hako-native-application-auth-tests"
      ;;
    stock-trade)
      # Test StockTrade snapshot contracts and native sessions
      swiftc "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Features/StockTrade/StockTradeModels.swift Tests/StockTradeModelsTests.swift -o "$test_output/hako-stocktrade-model-tests"
      "$test_output/hako-stocktrade-model-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/StockTrade/StockTradeModels.swift Hako/Features/StockTrade/StockTradeClient.swift Tests/StockTradeRoutingTests.swift -o "$test_output/hako-stocktrade-routing-tests"
      "$test_output/hako-stocktrade-routing-tests"
      if [[ "$(uname -s)" == "Linux" ]]; then
        ios_sdk="${HAKO_IOS_SDK:?Set HAKO_IOS_SDK to typecheck native Cerno sessions on Linux}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc ShareShared/HakoHTTPUserAgent.swift -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" "${route_sources[@]}" Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/HakoServer/AuthenticatedServerAccess.swift Hako/Shared/HakoServer/ConsoleSecurity.swift Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Hako/Shared/HakoServer/ConsoleSessionRestoration.swift Hako/Shared/HakoServer/HakoServerCompatibility.swift Hako/Shared/HakoServer/ConsoleClient.swift Hako/Shared/HakoServer/NativeApplicationAuthorization.swift Hako/Features/StockTrade/StockTradeModels.swift Hako/Features/StockTrade/StockTradeClient.swift Hako/Features/StockTrade/StockTradeStrategyModels.swift Hako/Features/StockTrade/StockTradeWorkflowModels.swift Hako/Shared/Network/LocalNetworkService.swift Hako/Features/StockTrade/StockTradeStore.swift Tests/StockTradeSessionTests.swift
        printf 'Cerno native session tests typechecked against iOS SDK; runtime execution requires macOS.\n'
      else
        swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/HakoServer/AuthenticatedServerAccess.swift Hako/Shared/HakoServer/ConsoleSecurity.swift Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Hako/Shared/HakoServer/ConsoleSessionRestoration.swift Hako/Shared/HakoServer/HakoServerCompatibility.swift Hako/Shared/HakoServer/ConsoleClient.swift Hako/Shared/HakoServer/NativeApplicationAuthorization.swift Hako/Features/StockTrade/StockTradeModels.swift Hako/Features/StockTrade/StockTradeClient.swift Hako/Features/StockTrade/StockTradeStrategyModels.swift Hako/Features/StockTrade/StockTradeWorkflowModels.swift Hako/Shared/Network/LocalNetworkService.swift Hako/Features/StockTrade/StockTradeStore.swift Tests/StockTradeSessionTests.swift -o "$test_output/hako-stocktrade-session-tests"
        "$test_output/hako-stocktrade-session-tests"
      fi
      ;;
    cerno)
      # Test Cerno workflow task contracts
      swiftc "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Features/StockTrade/StockTradeModels.swift Hako/Features/StockTrade/StockTradeStrategyModels.swift Hako/Features/StockTrade/StockTradeWorkflowModels.swift Tests/StockTradeWorkflowTests.swift -o "$test_output/hako-cerno-workflow-tests"
      "$test_output/hako-cerno-workflow-tests"
      swiftc Hako/Features/StockTrade/StockTradeStrategyModels.swift Tests/StockTradeStrategyTests.swift -o "$test_output/hako-cerno-strategy-tests"
      "$test_output/hako-cerno-strategy-tests" Tests/Fixtures/cerno-strategy.json
      ;;
    console)
      # Typecheck Console client without signing
      swiftc Hako/Features/DeviceManagement/DeviceAndroidProtocol.swift Tests/DeviceAndroidTests.swift -o "$test_output/hako-android-device-tests"
      "$test_output/hako-android-device-tests"
      swiftc Hako/Features/DeviceManagement/DeviceKageAndroidProtocol.swift Tests/DeviceKageAndroidTests.swift -o "$test_output/hako-kage-android-tests"
      swiftc Hako/Features/DeviceManagement/DeviceFilesProtocol.swift Tests/DeviceFilesTests.swift -o "$test_output/hako-device-files-tests"
      "$test_output/hako-device-files-tests"
      "$test_output/hako-kage-android-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/HakoServer/AuthenticatedServerAccess.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 -typecheck Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/HakoServer/ConsoleSecurity.swift Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Hako/Shared/HakoServer/ConsoleSessionRestoration.swift Hako/Shared/HakoServer/HakoServerCompatibility.swift Hako/Shared/HakoServer/ConsoleClient.swift
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/HakoServer/AuthenticatedServerAccess.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 -typecheck Hako/Shared/Infrastructure/HakoError.swift Hako/Features/CloudServers/ECSModels.swift Hako/Shared/HakoServer/ConsoleSecurity.swift Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Hako/Features/DeviceManagement/ConsoleAgentRegistration.swift Hako/Shared/HakoServer/ServerJSON.swift Hako/Features/DeviceManagement/ConsoleAgent.swift Hako/Features/DeviceManagement/ConsoleAgentProtocol.swift Hako/Shared/HakoServer/ConsoleSessionRestoration.swift Hako/Shared/HakoServer/HakoServerCompatibility.swift Hako/Shared/HakoServer/ConsoleClient.swift Hako/Features/DeviceManagement/AgentRequestSocket.swift Hako/Features/CodeWorkshop/WorkshopRequestSocket.swift Hako/Features/DeviceManagement/DeviceManagementInventory.swift Hako/Features/DeviceManagement/DeviceConnections.swift Hako/Features/DeviceManagement/AgentLanTransport.swift Hako/Features/DeviceManagement/DeviceProcessProtocol.swift Hako/Features/DeviceManagement/DeviceServiceProtocol.swift Hako/Features/DeviceManagement/DeviceKageAndroidProtocol.swift Hako/Features/DeviceManagement/HakoAgents.swift Hako/Features/DeviceManagement/DeviceManagementClient.swift Hako/Features/CodeWorkshop/WorkshopModels.swift Hako/Features/CodeWorkshop/WorkshopCollaborationModels.swift Hako/Features/CodeWorkshop/WorkshopTranscript.swift Hako/Features/CodeWorkshop/WorkshopEventStream.swift Hako/Shared/Network/LocalNetworkEndpoint.swift Hako/Shared/Network/LocalNetworkService.swift ShareShared/HakoShareKeychain.swift ShareShared/WorkshopPairing.swift Hako/Features/CodeWorkshop/WorkshopLocalSocket.swift Hako/Features/CodeWorkshop/WorkshopHTTPFiles.swift Hako/Features/CodeWorkshop/WorkshopDraft.swift Hako/Features/CodeWorkshop/WorkshopMessage.swift Hako/Features/CodeWorkshop/WorkshopTranscriptRenderer.swift Hako/Features/CodeWorkshop/WorkshopPersistence.swift Hako/Features/CodeWorkshop/WorkshopDiagnosticOutbox.swift Hako/Features/CodeWorkshop/WorkshopNetworkConfiguration.swift Hako/Features/CodeWorkshop/WorkshopQuota.swift Hako/Features/CodeWorkshop/WorkshopFileModels.swift Hako/Features/CodeWorkshop/WorkshopProjectImageDisk.swift Hako/Features/CodeWorkshop/WorkshopRestoration.swift Hako/Features/CodeWorkshop/WorkshopArchivedImageCleanup.swift Hako/Features/CodeWorkshop/WorkshopLegacyMigration.swift Hako/Shared/Infrastructure/Tokens/HakoPublicConnections.swift Hako/Shared/Infrastructure/Tokens/HakoRouteTokens.swift Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift ShareShared/HakoShareInbox.swift ShareShared/HakoShareDelivery.swift Hako/Features/CodeWorkshop/WorkshopStore.swift Hako/Features/CodeWorkshop/WorkshopTakeoverModels.swift Hako/Features/CodeWorkshop/WorkshopConversation.swift Hako/Features/CodeWorkshop/WorkshopQuickPrompts.swift Hako/Features/CodeWorkshop/WorkshopPromptLibrary.swift Tests/Fixtures/WorkshopIOSHostContracts.swift
      swiftc Hako/Shared/HakoServer/ConsoleSessionRestoration.swift Tests/ConsoleSessionRestorationTests.swift -o "$test_output/hako-session-restoration-tests"
      "$test_output/hako-session-restoration-tests"
      swiftc Hako/Shared/HakoServer/ServerJSON.swift Hako/Features/DeviceManagement/ConsoleAgent.swift Hako/Features/DeviceManagement/ConsoleAgentProtocol.swift Tests/ConsoleAgentProtocolTests.swift -o "$test_output/hako-agent-protocol-tests"
      "$test_output/hako-agent-protocol-tests"
      swiftc Hako/Shared/HakoServer/ServerJSON.swift Hako/Features/DeviceManagement/ConsoleAgent.swift Hako/Features/DeviceManagement/ConsoleAgentProtocol.swift Hako/Features/DeviceManagement/HakoAgents.swift Tests/HakoAgentsTests.swift -o "$test_output/hako-agent-catalog-tests"
      "$test_output/hako-agent-catalog-tests"
      swiftc Hako/Features/DeviceManagement/DeviceProcessProtocol.swift Tests/DeviceProcessTests.swift -o "$test_output/hako-process-tests"
      "$test_output/hako-process-tests"
      swiftc Hako/Features/DeviceManagement/DeviceResourceHistory.swift Tests/DeviceResourceHistoryTests.swift -o "$test_output/hako-resource-history-tests"
      "$test_output/hako-resource-history-tests"
      swiftc Hako/Shared/HakoServer/ServerJSON.swift Hako/Features/DeviceManagement/ConsoleAgent.swift Hako/Features/DeviceManagement/ConsoleAgentProtocol.swift Hako/Features/DeviceManagement/DeviceServiceProtocol.swift Tests/DeviceServiceTests.swift -o "$test_output/hako-service-tests"
      "$test_output/hako-service-tests"
      swiftc Hako/Features/DeviceManagement/DeviceAgentVersions.swift Tests/DeviceAgentVersionTests.swift -o "$test_output/hako-agent-version-tests"
      "$test_output/hako-agent-version-tests"
      swiftc Hako/Shared/HakoServer/ServerJSON.swift Hako/Features/DeviceManagement/ConsoleAgent.swift Hako/Features/DeviceManagement/ConsoleAgentProtocol.swift Hako/Features/DeviceManagement/DeviceManagementInventory.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/Infrastructure/HakoError.swift Hako/Features/DeviceManagement/DeviceConnections.swift Tests/DeviceManagementInventoryTests.swift -o "$test_output/hako-device-management-tests"
      "$test_output/hako-device-management-tests"
      swiftc Hako/Features/DeviceManagement/ConsoleAgentRegistration.swift Tests/ConsoleAgentRegistrationTests.swift -o "$test_output/hako-agent-registration-tests"
      "$test_output/hako-agent-registration-tests"
      swiftc Hako/Features/DeviceManagement/DeviceSSHCredentials.swift Hako/Features/DeviceManagement/DeviceTerminalSync.swift Tests/DeviceTerminalSyncTests.swift -o "$test_output/hako-terminal-sync-tests"
      "$test_output/hako-terminal-sync-tests"
      swiftc Hako/Features/DeviceManagement/DeviceSSHCredentials.swift Tests/DeviceSSHCredentialsTests.swift -o "$test_output/hako-device-ssh-tests"
      "$test_output/hako-device-ssh-tests"
      swiftc Hako/Features/DeviceManagement/AndroidH264Stream.swift Tests/AndroidH264StreamTests.swift -o "$test_output/hako-video-tests"
      "$test_output/hako-video-tests"
      swiftc Hako/Features/DeviceManagement/AndroidVideoShutdown.swift Tests/AndroidVideoShutdownTests.swift -o "$test_output/hako-video-shutdown-tests"
      "$test_output/hako-video-shutdown-tests"
      swiftc Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Tests/ConsoleWebLoginTests.swift -o "$test_output/hako-web-login-tests"
      "$test_output/hako-web-login-tests"
      swiftc Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Hako/Features/Notifications/HakoNotification.swift Tests/NotificationTests.swift -o "$test_output/hako-notification-tests"
      "$test_output/hako-notification-tests"
      swiftc Hako/Shared/Infrastructure/SecureStorage.swift -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/HakoServer/ConsoleSecurity.swift Tests/ConsoleIdentityTests.swift -o "$test_output/hako-identity-tests"
      "$test_output/hako-identity-tests"
      ;;
    applications)
      swiftc Hako/Shared/HakoServer/ConsoleWebLoginProtocol.swift Hako/Shared/HakoServer/ConsoleLoginPromptProtocol.swift Hako/Features/ServerManagement/ConsoleApplicationProtocol.swift Tests/ConsoleApplicationTests.swift -o "$test_output/hako-application-tests"
      "$test_output/hako-application-tests"
      ;;
    application-order)
      # Test application ordering
      swiftc Hako/App/HakoApplicationOrder.swift Tests/HakoApplicationOrderTests.swift -o "$test_output/hako-application-order-tests"
      "$test_output/hako-application-order-tests"
      ;;
    compass)
      swiftc Hako/Features/Compass/CompassReading.swift Tests/CompassTests.swift -o "$test_output/hako-compass-tests"
      "$test_output/hako-compass-tests"
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -swift-version 5 -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/compass-ios-modules" Hako/Features/Compass/CompassReading.swift Hako/Features/Compass/CompassStore.swift Hako/Features/Compass/CompassDialView.swift Hako/Features/Compass/CompassView.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/Infrastructure/HakoClipboard.swift Tests/Fixtures/CompassUIContracts.swift
      fi
      ;;
    router)
      # Test TP-LINK router protocol and transport
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Features/Router/RouterProtocol.swift Hako/Features/Router/RouterResources.swift Hako/Features/Router/RouterIPv6.swift Hako/Features/Router/RouterChanges.swift Hako/Features/Router/RouterRequestInterface.swift Hako/Features/Router/RouterClient.swift Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Tests/RouterTests.swift Tests/RouterIPv6Tests.swift Tests/RouterConnectionRoutingTests.swift Tests/Fixtures/ConnectionFRPStub.swift -o "$test_output/hako-router-tests"
      "$test_output/hako-router-tests"
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/router-ios-modules" "${route_sources[@]}" Hako/Shared/Infrastructure/SecureStorage.swift Hako/Features/Router/RouterProtocol.swift Hako/Features/Router/RouterResources.swift Hako/Features/Router/RouterIPv6.swift Hako/Features/Router/RouterChanges.swift Hako/Features/Router/RouterStyle.swift Hako/Features/Router/RouterConfigurationEditor.swift Hako/Features/Router/RouterIPv6ConfigurationView.swift Hako/Features/Router/RouterResourceView.swift Hako/Shared/UI/HakoLabeledValue.swift Hako/Shared/UI/HakoFormTextInput.swift Tests/Fixtures/RouterIPv6UIContracts.swift
      fi
      ;;
    cloud-recovery)
      # Test iCloud recovery policies
      swiftc Hako/Shared/Infrastructure/CloudPreferenceState.swift Hako/Shared/Infrastructure/HakoBackupPolicy.swift Hako/Features/CodeWorkshop/WorkshopBackup.swift Hako/Features/Investment/InvestmentBackup.swift Hako/Features/InvestmentReference/FinanceDataBackup.swift Tests/CloudRecoveryPolicyTests.swift -o "$test_output/hako-cloud-recovery-tests"
      "$test_output/hako-cloud-recovery-tests"
      swiftc Hako/Shared/Infrastructure/SecureStorage.swift Tests/CloudKeychainTests.swift -o "$test_output/hako-cloud-keychain-tests"
      "$test_output/hako-cloud-keychain-tests"
      swiftc Hako/Shared/Infrastructure/HakoBackupPolicy.swift Tests/StartupPerformanceTests.swift -o "$test_output/hako-startup-performance-tests"
      "$test_output/hako-startup-performance-tests"
      ;;
    execution-diagnostics)
      # Test execution diagnostics
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Tests/ExecutionDiagnosticsTests.swift -o "$test_output/hako-execution-diagnostics-tests"
      "$test_output/hako-execution-diagnostics-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Features/Investment/InvestmentDiagnostics.swift Tests/InvestmentDiagnosticsTests.swift -o "$test_output/hako-investment-diagnostics-tests"
      "$test_output/hako-investment-diagnostics-tests"
      ;;
    tokens)
      # The in-memory fixtures supply the storage protocol on platforms without Security.
      token_storage=()
      if [[ "$(uname -s)" == "Darwin" ]]; then token_storage=(Hako/Shared/Infrastructure/SecureStorage.swift); fi
      swiftc ${token_storage[@]+"${token_storage[@]}"} Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Tests/HakoTokenVaultTests.swift -o "$test_output/hako-token-vault-tests"
      "$test_output/hako-token-vault-tests"
      swiftc ${token_storage[@]+"${token_storage[@]}"} Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoTokenMetadata.swift Tests/HakoTokenMetadataTests.swift -o "$test_output/hako-token-metadata-tests"
      "$test_output/hako-token-metadata-tests"
      ;;
    route-tokens)
      swiftc "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Tests/HakoPublicConnectionTests.swift -o "$test_output/hako-public-connection-tests"
      "$test_output/hako-public-connection-tests"
      swiftc "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Features/Containers/CaddyProxyProtocol.swift Hako/Features/Containers/CaddyRouteTokenPlan.swift Tests/HakoRouteTokenTests.swift -o "$test_output/hako-route-token-tests"
      "$test_output/hako-route-token-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/FRP/FRPHTTPLineAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Qinglong/QinglongProtocol.swift Hako/Features/Qinglong/QinglongClient.swift Hako/Features/Router/RouterProtocol.swift Hako/Features/Router/RouterResources.swift Hako/Features/Router/RouterIPv6.swift Hako/Features/Router/RouterChanges.swift Hako/Features/Router/RouterRequestInterface.swift Hako/Features/Router/RouterClient.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoClient.swift Hako/Features/VictoriaLogs/VictoriaLogsModels.swift Hako/Features/VictoriaLogs/VictoriaLogsFilters.swift Hako/Features/VictoriaLogs/VictoriaLogsClient.swift Hako/Shared/Network/LocalNetworkEndpoint.swift Hako/Features/CodeWorkshop/WorkshopNetworkConfiguration.swift Tests/HakoRouteRequestTests.swift -o "$test_output/hako-route-request-tests"
      "$test_output/hako-route-request-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneCommandProtocol.swift Hako/Features/Containers/ArcaneTerminalTransport.swift Hako/Features/Containers/CaddyProxyProtocol.swift Hako/Features/Containers/CaddyProxyDocument.swift Hako/Features/Containers/CaddyFileSyntax.swift Hako/Features/Containers/CaddyMapParser.swift Hako/Features/Containers/CaddyProxyApply.swift Tests/CaddyProxyTests.swift -o "$test_output/hako-caddy-proxy-tests"
      "$test_output/hako-caddy-proxy-tests"
      swiftc Hako/Features/Containers/CaddyProxyProtocol.swift Hako/Features/Containers/CaddyProxyDocument.swift Hako/Features/Containers/CaddyFileSyntax.swift Hako/Features/Containers/CaddyMapParser.swift Hako/Features/Containers/CaddyFileImporter.swift Tests/CaddyImportTests.swift -o "$test_output/hako-caddy-import-tests"
      "$test_output/hako-caddy-import-tests"
      swiftc Hako/Features/Containers/CaddyProxyProtocol.swift Hako/Features/Containers/CaddyProxyDocument.swift Hako/Features/Containers/CaddyFileSyntax.swift Hako/Features/Containers/CaddyMapParser.swift Hako/Features/Containers/CaddyFileImporter.swift Hako/Features/Containers/CaddyProxySavedDraft.swift Tests/CaddyProxyDraftTests.swift -o "$test_output/hako-caddy-draft-tests"
      "$test_output/hako-caddy-draft-tests"
      ;;
    route-token-ui)
      # Native iOS typechecking also runs with the configured Windows/WSL SDK.
      ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
      ios_resource_flags=()
      if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
      swiftc ShareShared/HakoHTTPUserAgent.swift -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/Infrastructure/HakoClipboard.swift Hako/Shared/UI/HakoClipboardCopyButton.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoPublicConnections.swift Hako/Shared/Infrastructure/Tokens/HakoRouteTokens.swift Hako/Shared/Infrastructure/HakoConnectionHeader.swift Hako/Shared/UI/HakoSecureTextBuffer.swift Hako/Shared/UI/HakoSecureTextEditor.swift Hako/Shared/UI/HakoConnectionHTTPFields.swift Hako/Shared/UI/HakoRouteAuthenticationFields.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/Shared/UI/HakoUnderlineTabs.swift Hako/App/Settings/HakoRouteTokensView.swift Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/FRP/FRPHTTPLineAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Qinglong/QinglongProtocol.swift Hako/Features/Qinglong/QinglongClient.swift Hako/Features/Qinglong/QinglongSettingsView.swift Hako/Features/Router/RouterProtocol.swift Hako/Features/Router/RouterResources.swift Hako/Features/Router/RouterIPv6.swift Hako/Features/Router/RouterChanges.swift Hako/Features/Router/RouterRequestInterface.swift Hako/Features/Router/RouterClient.swift Hako/Features/Router/RouterConnectionViews.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoClient.swift Hako/Features/Mihomo/MihomoStyle.swift Hako/Features/Mihomo/MihomoSettingsView.swift Hako/Features/VictoriaLogs/VictoriaLogsModels.swift Hako/Features/VictoriaLogs/VictoriaLogsFilters.swift Hako/Features/VictoriaLogs/VictoriaLogsClient.swift Hako/Features/VictoriaLogs/VictoriaLogsCredentials.swift Hako/Features/VictoriaLogs/VictoriaLogsDropdown.swift Hako/Features/VictoriaLogs/VictoriaLogsSettingsView.swift Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneCommandProtocol.swift Hako/Features/Containers/ArcaneTerminalTransport.swift Hako/Features/Containers/CaddyProxyProtocol.swift Hako/Features/Containers/CaddyProxyDocument.swift Hako/Features/Containers/CaddyFileSyntax.swift Hako/Features/Containers/CaddyMapParser.swift Hako/Features/Containers/CaddyFileImporter.swift Hako/Features/Containers/CaddyProxyApply.swift Hako/Features/Containers/CaddyProxySavedDraft.swift Hako/Features/Containers/CaddyProxyDraftPersistence.swift Hako/Features/Containers/CaddyRouteTokenPlan.swift Hako/Features/Containers/CaddyProxyData.swift Hako/Features/Containers/CaddyProxyView.swift Hako/Features/Containers/CaddyProxyImportView.swift Hako/Shared/Network/LocalNetworkEndpoint.swift Hako/Features/CodeWorkshop/WorkshopNetworkConfiguration.swift Hako/Features/CodeWorkshop/WorkshopNetworkSettings.swift Hako/Features/StockTrade/StockTradeModels.swift Hako/Features/StockTrade/StockTradeStrategyModels.swift Hako/Features/StockTrade/StockTradeWorkflowModels.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Features/StockTrade/StockTradePresentation.swift Hako/Shared/UI/HakoLabeledValue.swift Hako/Features/StockTrade/StockTradeConnectionSettingsView.swift Hako/Shared/HakoServer/ServerJSON.swift Hako/Features/DeviceManagement/DeviceSecretsView.swift Tests/Fixtures/HakoRouteUIContracts.swift
      swiftc Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift -swift-version 5 -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoTokenMetadata.swift Hako/Shared/Infrastructure/Tokens/HakoCredentialValidator.swift Hako/Shared/Infrastructure/Tokens/HakoCredentialValidationHTTP.swift Hako/Shared/Infrastructure/HakoApplicationIconSource.swift ShareShared/HakoShareInbox.swift ShareShared/HakoShareDelivery.swift Hako/Shared/HakoServer/RemoteNotificationPolicy.swift Hako/Shared/HakoServer/ApplicationNotificationRegistry.swift Hako/Shared/GitHub/GitHubRepository.swift Hako/Features/*/*GitHubTarget.swift Hako/App/HakoApplicationModule.swift Hako/App/HakoApplications.swift Hako/Features/*/*ApplicationModule.swift Hako/Shared/Infrastructure/EquityPrices.swift Hako/Shared/Infrastructure/LongbridgeRequest.swift Hako/Features/Investment/InvestmentCredentialValidators.swift Hako/Features/Crypto/CryptoCredentialValidators.swift Hako/Shared/Infrastructure/Tokens/HakoTokens.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/SettingsSheet.swift Hako/Shared/UI/HakoSecureTextBuffer.swift Hako/Shared/UI/HakoSecureTextEditor.swift Hako/App/Settings/HakoTokensView.swift Hako/Shared/Navigation/HakoPinnedPage.swift Tests/Fixtures/HakoApplicationCompositionStubs.swift Tests/HakoApplicationRegistrationTests.swift
      ;;
    registration)
      # Test child registration and credential validation
      swiftc -swift-version 5 Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoCredentialValidator.swift Tests/HakoCredentialValidatorTests.swift -o "$test_output/hako-credential-validator-tests"
      "$test_output/hako-credential-validator-tests"
      swiftc Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift -swift-version 5 -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoTokenMetadata.swift Hako/Shared/Infrastructure/Tokens/HakoCredentialValidator.swift Hako/Shared/Infrastructure/Tokens/HakoCredentialValidationHTTP.swift Hako/Shared/Infrastructure/HakoApplicationIconSource.swift ShareShared/HakoShareInbox.swift ShareShared/HakoShareDelivery.swift Hako/Shared/HakoServer/RemoteNotificationPolicy.swift Hako/Shared/HakoServer/ApplicationNotificationRegistry.swift Hako/Shared/GitHub/GitHubRepository.swift Hako/Features/*/*GitHubTarget.swift Hako/App/HakoApplicationModule.swift Hako/App/HakoApplications.swift Hako/Features/*/*ApplicationModule.swift Hako/Shared/Infrastructure/EquityPrices.swift Hako/Shared/Infrastructure/LongbridgeRequest.swift Hako/Features/Investment/InvestmentCredentialValidators.swift Hako/Features/Crypto/CryptoCredentialValidators.swift Hako/Shared/Navigation/HakoPinnedPage.swift Tests/Fixtures/HakoApplicationCompositionStubs.swift Tests/HakoApplicationRegistrationTests.swift -o "$test_output/hako-application-registration-tests"
      "$test_output/hako-application-registration-tests" Tests/Fixtures/financial-tokens-v1.json
      ;;
    shortcuts)
      # Test shortcut history retries
      swiftc Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/HakoError.swift Hako/App/HakoShortcutHistory.swift Hako/Shared/Infrastructure/HakoShortcutSkip.swift Hako/Shared/Infrastructure/HakoShortcutExecution.swift Hako/App/HakoShortcutRegistry.swift Tests/HakoShortcutRetryTests.swift -o "$test_output/hako-shortcut-retry-tests"
      "$test_output/hako-shortcut-retry-tests"
      swiftc Hako/Shared/Backup/HakoDataBackup.swift Hako/Shared/GoogleDrive/GoogleDriveModels.swift Hako/Shared/GoogleDrive/GoogleDriveClient.swift Tests/GoogleDriveBackupTests.swift -o "$test_output/hako-google-drive-tests"
      "$test_output/hako-google-drive-tests"
      swiftc Hako/Shared/Backup/HakoDataBackup.swift Hako/Shared/Backup/HakoBackupTargets.swift Hako/Features/Investment/InvestmentBackupSchedule.swift Tests/DataBackupTests.swift -o "$test_output/hako-data-backup-tests"
      "$test_output/hako-data-backup-tests"
      swiftc Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/HakoShortcutSkip.swift Hako/Shared/Infrastructure/HakoShortcutExecution.swift Hako/Shared/Backup/HakoDataBackup.swift Hako/Features/Investment/InvestmentBackupSchedule.swift Hako/Features/Investment/InvestmentDataBackup.swift Tests/InvestmentDataBackupTests.swift -o "$test_output/hako-investment-data-backup-tests"
      "$test_output/hako-investment-data-backup-tests"
      swiftc Hako/Shared/Backup/HakoDataBackup.swift Hako/Shared/Backup/HakoBackupTargets.swift Hako/Shared/Backup/WebDAVBackupClient.swift Tests/WebDAVBackupTests.swift -o "$test_output/hako-webdav-backup-tests"
      "$test_output/hako-webdav-backup-tests"
      ;;
    secure-storage)
      # Test host secure storage contract
      swiftc -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/SecureStorage.swift Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneKeychain.swift Hako/Features/CloudServers/ECSModels.swift Hako/Features/CloudServers/ECSKeychain.swift Tests/CredentialStorageTests.swift -o "$test_output/hako-credential-tests"
      "$test_output/hako-credential-tests"
      ;;
    usage)
      github_catalog_sources=(Hako/Shared/GitHub/GitHubRepository.swift Hako/Shared/GitHub/GitHubSettings.swift Hako/Features/*/*GitHubTarget.swift Tests/Fixtures/GitHubApplicationRegistry.swift Hako/Shared/Infrastructure/CloudPreferenceState.swift Hako/App/Settings/GitHubCatalog.swift Hako/Shared/GitHub/GitHubSelection.swift Hako/Features/Crypto/CryptoGitHubRepository.swift)
      swiftc "${github_catalog_sources[@]}" Hako/Shared/GitHub/GitHubService.swift Hako/Features/Notebook/NotebookLibrary.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Features/Notebook/NotebookMarkdown.swift Hako/Features/Notebook/NotebookBook.swift Hako/Features/Notebook/NotebookImage.swift Hako/Features/Notebook/NotebookTodos.swift Hako/Features/Notebook/NotebookRequest.swift Hako/Shared/Infrastructure/AssistantContext.swift Hako/Shared/Infrastructure/AssistantSkills.swift Hako/Features/Notebook/NotebookContext.swift Hako/Features/Notebook/NotebookSkills.swift Hako/Shared/Infrastructure/WebSearch.swift Hako/Features/Notebook/NotebookSearch.swift Hako/Features/Notebook/NotebookWebClip.swift Hako/Features/Notebook/NotebookSync.swift Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Tests/NotebookTests.swift -o "$test_output/hako-notebook-tests"
      "$test_output/hako-notebook-tests"
      swiftc "${github_catalog_sources[@]}" Hako/Shared/Infrastructure/HakoError.swift Tests/GitHubCatalogTests.swift -o "$test_output/hako-github-catalog-tests"
      "$test_output/hako-github-catalog-tests"
      ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
      ios_resource_flags=()
      if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
      swiftc ShareShared/HakoHTTPUserAgent.swift -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" "${github_catalog_sources[@]}" Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/GitHub/GitHubTokenStore.swift Hako/Shared/GitHub/GitHubService.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/SettingsSheet.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoDeleteConfirmation.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/App/Settings/GitHubSettingsSheet.swift Hako/Shared/UI/GitHubRepositoryPicker.swift Tests/Fixtures/GitHubSettingsContracts.swift \
        Hako/Shared/Infrastructure/LanguageModel.swift Hako/Shared/Infrastructure/LanguageModelImages.swift Hako/Shared/Infrastructure/LanguageModelStreaming.swift Hako/Shared/Infrastructure/LanguageModelPresets.swift Hako/Shared/Infrastructure/LanguageModelAPIErrors.swift \
        Hako/Shared/Infrastructure/AssistantComposerDraft.swift Hako/Shared/UI/AssistantMessageViews.swift Hako/Shared/UI/HakoUnderlineTabs.swift Hako/Shared/UI/HakoSecureTextEditor.swift Hako/Shared/UI/HakoSecureTextBuffer.swift Hako/App/Settings/LanguageModelSettingsSheet.swift \
        Hako/Shared/UI/AssistantMarkdown.swift Hako/Shared/UI/AssistantHTML.swift Hako/Shared/UI/AssistantReplyView.swift Hako/Shared/UI/AssistantReplyChoices.swift Hako/Shared/UI/AssistantTableLayout.swift Hako/Shared/UI/AssistantPreviewTabs.swift Hako/Shared/UI/AssistantConfirmedPreview.swift \
        Hako/Shared/UI/AssistantPhotoImporter.swift Hako/Shared/UI/AssistantPhotoPreview.swift Hako/Shared/UI/SheetPageCapture.swift Hako/Features/Notebook/NotebookLibrary.swift \
        Hako/Features/Notebook/NotebookMarkdown.swift Hako/Features/Notebook/NotebookBook.swift Hako/Features/Notebook/NotebookImage.swift Hako/Features/Notebook/NotebookTodos.swift Hako/Features/Notebook/NotebookSync.swift Hako/Features/Notebook/NotebookRequest.swift Hako/Shared/Infrastructure/AssistantContext.swift Hako/Shared/Infrastructure/AssistantSkills.swift Hako/Features/Notebook/NotebookContext.swift Hako/Features/Notebook/NotebookSkills.swift Hako/Shared/Infrastructure/WebSearch.swift Hako/Features/Notebook/NotebookSearch.swift Hako/Features/Notebook/NotebookWebClip.swift Hako/Features/Notebook/NotebookClipBrowser.swift Hako/Shared/Infrastructure/WebSearchService.swift Hako/App/Settings/WebSearchSettingsSheet.swift Hako/Shared/Infrastructure/AssistantHarness.swift Hako/Features/Notebook/NotebookAgent.swift Hako/Features/Notebook/NotebookStore.swift \
        Hako/Features/Notebook/NotebookView.swift Hako/Features/Notebook/NotebookEditing.swift Hako/Features/Notebook/NotebookDetail.swift Hako/Features/Notebook/NotebookSettings.swift Tests/Fixtures/NotebookContracts.swift
      # Test usage storage and GitHub merge
      swiftc Hako/Features/Usage/UsagePresentation.swift Tests/UsagePresentationTests.swift -o "$test_output/hako-usage-presentation-tests"
      "$test_output/hako-usage-presentation-tests"
      swiftc -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/HakoError.swift Hako/Features/Usage/UsageModels.swift Hako/Shared/Infrastructure/CSV.swift Hako/Features/Usage/UsageCSV.swift Tests/CoreTests.swift -o "$test_output/hako-core-tests"
      "$test_output/hako-core-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/SecureStorage.swift -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/HakoError.swift Hako/Features/Usage/UsageModels.swift Hako/Shared/Infrastructure/CSV.swift Hako/Features/Usage/UsageCSV.swift Hako/Shared/GitHub/GitHubSettings.swift Hako/Shared/GitHub/GitHubTokenStore.swift Hako/Shared/GitHub/GitHubRepository.swift Hako/Shared/GitHub/GitHubService.swift Hako/Features/Usage/UsageGitHub.swift Hako/Features/Usage/UsageSync.swift Tests/GitHubTests.swift -o "$test_output/hako-github-tests"
      "$test_output/hako-github-tests"
      ;;
    proxy-removal)
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Tests/HTTPUserAgentTests.swift -o "$test_output/hako-user-agent-tests"
      "$test_output/hako-user-agent-tests"
      # Reject removed Sora HTTP proxy headers
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Tests/HTTPTransportProxyRemovalTests.swift -o "$test_output/hako-proxy-removal-tests"
      "$test_output/hako-proxy-removal-tests"
      ;;
    sports)
      # Test sports records, timestamps and annual GitHub synchronization
      swiftc Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Features/Sports/SportsModels.swift Tests/SportsTests.swift -o "$test_output/hako-sports-tests"
      "$test_output/hako-sports-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Features/Sports/SportsModels.swift Hako/Shared/GitHub/GitHubSettings.swift Hako/Shared/GitHub/GitHubRepository.swift Hako/Shared/GitHub/GitHubService.swift Hako/Features/Sports/SportsGitHub.swift Tests/SportsGitHubTests.swift -o "$test_output/hako-sports-github-tests"
      "$test_output/hako-sports-github-tests"
      swiftc Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Shared/GitHub/GitHubRepository.swift Hako/Features/Sports/SportsModels.swift Hako/Features/Sports/SportsGitHub.swift Tests/SportsRepositoryTests.swift -o "$test_output/hako-sports-repository-tests"
      "$test_output/hako-sports-repository-tests"
      ;;
    device-cards)
      if [[ "$(uname -s)" == Darwin || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/HakoServer/AuthenticatedServerAccess.swift Hako/Shared/Infrastructure/HakoConnectionHeader.swift Hako/Shared/Terminal/HakoTerminalDisplay.swift Hako/Shared/UI/SettingsSheet.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoDeleteConfirmation.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/Shared/UI/HakoConnectionHTTPFields.swift Hako/Shared/UI/HakoSecureTextBuffer.swift Hako/Shared/UI/HakoSecureTextEditor.swift Hako/Shared/UI/HakoShortcutBar.swift Hako/Features/DeviceManagement/DeviceSSHCredentials.swift Hako/Features/DeviceManagement/DeviceSSHPasswordPrompt.swift Hako/Features/DeviceManagement/DeviceTerminalSync.swift Hako/Features/DeviceManagement/DeviceTerminalBackupCrypto.swift Hako/Features/DeviceManagement/DeviceTerminalBackupSheet.swift Hako/Features/DeviceManagement/DeviceSSHTerminal.swift Hako/Features/DeviceManagement/DeviceSSHTerminalStore.swift Hako/Features/DeviceManagement/DeviceSSHConnectionEditor.swift Hako/Features/DeviceManagement/DeviceSSHTerminalView.swift Tests/Fixtures/DeviceTerminalHostContracts.swift
      fi
      # Test device card ordering, layout and scroll restoration
      swiftc Hako/Features/DeviceManagement/DeviceCardPresentation.swift Tests/DeviceCardPresentationTests.swift -o "$test_output/hako-device-card-tests"
      "$test_output/hako-device-card-tests"
      swiftc Hako/Features/DeviceManagement/DeviceSSHCredentials.swift Hako/Features/DeviceManagement/DeviceTerminalSync.swift Tests/DeviceTerminalSyncTests.swift -o "$test_output/hako-terminal-sync-tests"
      "$test_output/hako-terminal-sync-tests"
      swiftc Hako/Features/DeviceManagement/DeviceSSHCredentials.swift Tests/DeviceSSHCredentialsTests.swift -o "$test_output/hako-device-ssh-tests"
      "$test_output/hako-device-ssh-tests"
      swiftc Hako/Features/DeviceManagement/DeviceSSHCredentials.swift Hako/Features/DeviceManagement/DeviceSSHPasswordPrompt.swift Tests/DeviceSSHPasswordPromptTests.swift -o "$test_output/hako-device-password-tests"
      "$test_output/hako-device-password-tests"
      ;;
    arcane)
      # Test Arcane client protocols and networking
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 -typecheck Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneKeychain.swift Hako/Features/Containers/ArcaneComposeProtocol.swift Hako/Features/Containers/ArcaneStore.swift Hako/Features/Containers/ArcaneFilesStore.swift
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Tests/ArcaneTests.swift -o "$test_output/hako-arcane-tests"
      "$test_output/hako-arcane-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneKeychain.swift Hako/Features/Containers/ArcaneComposeProtocol.swift Hako/Features/Containers/ArcaneStore.swift Hako/Features/Containers/ArcaneFilesStore.swift Tests/ArcaneLoadingTests.swift -o "$test_output/hako-arcane-loading-tests"
      "$test_output/hako-arcane-loading-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Tests/ArcaneWorkspaceTests.swift -o "$test_output/hako-arcane-workspace-tests"
      "$test_output/hako-arcane-workspace-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneComposeProtocol.swift Tests/ArcaneComposeTests.swift -o "$test_output/hako-compose-tests"
      "$test_output/hako-compose-tests"
      swiftc Hako/Shared/UI/HakoCodeSyntax.swift Tests/ArcaneSyntaxTests.swift -o "$test_output/hako-arcane-syntax-tests"
      "$test_output/hako-arcane-syntax-tests"
      swiftc Hako/Shared/UI/HakoEditorLines.swift Tests/ArcaneEditorLinesTests.swift -o "$test_output/hako-arcane-editor-lines-tests"
      "$test_output/hako-arcane-editor-lines-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneHostData.swift Tests/ArcaneHostTests.swift -o "$test_output/hako-arcane-host-tests"
      "$test_output/hako-arcane-host-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneCommandProtocol.swift Hako/Features/Containers/ArcaneTerminalTransport.swift Tests/ArcaneCommandTests.swift -o "$test_output/hako-arcane-command-tests"
      "$test_output/hako-arcane-command-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 Hako/Features/Containers/ArcaneProtocol.swift Hako/Features/Containers/ArcaneWorkspaceProtocol.swift Hako/Features/Containers/ArcaneHostProtocol.swift Hako/Features/Containers/ArcaneClient.swift Hako/Features/Containers/ArcaneKeychain.swift Hako/Features/Containers/ArcaneComposeProtocol.swift Hako/Features/Containers/ArcaneStore.swift Hako/Features/Containers/ArcaneFilesStore.swift Hako/Features/Containers/ArcaneCommandProtocol.swift Hako/Features/Containers/ArcaneTerminalTransport.swift Hako/Features/Containers/ArcaneCommandsData.swift Tests/ArcaneCommandDataTests.swift -o "$test_output/hako-arcane-command-data-tests"
      "$test_output/hako-arcane-command-data-tests"
      ;;
    headplane)
      # Test Headplane sessions, wire protocol and mutation recovery
      swiftc ShareShared/HakoHTTPUserAgent.swift -target arm64-apple-macos14.0 Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Headplane/HeadplaneProtocol.swift Hako/Features/Headplane/HeadplaneStream.swift Hako/Features/Headplane/HeadplaneClient.swift Hako/Features/Headplane/HeadplaneStore.swift Tests/HeadplaneTests.swift -o "$test_output/hako-headplane-tests"
      "$test_output/hako-headplane-tests"
      ;;
    logs)
      # Test local application logs and credential redaction
      swiftc Hako/Shared/HakoServer/RemoteNotificationPolicy.swift Hako/Shared/HakoServer/ApplicationNotificationRegistry.swift Tests/ApplicationNotificationRegistryTests.swift -o "$test_output/hako-notification-registry-tests"
      "$test_output/hako-notification-registry-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Tests/HakoLogTests.swift -o "$test_output/hako-log-tests"
      "$test_output/hako-log-tests"
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/logs-ios-modules" \
          Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/Logging/HakoDiagnosticStore.swift \
          Hako/Shared/Infrastructure/HakoClipboard.swift Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift \
          Hako/Shared/UI/HakoDeleteConfirmation.swift Hako/Shared/UI/SettingsSheet.swift \
          Hako/Shared/Infrastructure/Logging/HakoLogsView.swift
      fi
      ;;
    victoria-logs)
      # Test VictoriaLogs queries and connection policies
      vlogs_model_sources=(
        Hako/Features/VictoriaLogs/VictoriaLogsModels.swift
        Hako/Features/VictoriaLogs/VictoriaLogsFilters.swift
        Hako/Features/VictoriaLogs/VictoriaLogsOverviewModels.swift
        Hako/Features/VictoriaLogs/VictoriaLogsUserAgents.swift
        Hako/Features/VictoriaLogs/VictoriaLogsOverviewClient.swift
        Hako/Features/VictoriaLogs/VictoriaLogsClient.swift
        Hako/Features/VictoriaLogs/VictoriaLogsCredentials.swift
        Hako/Features/VictoriaLogs/VictoriaLogsAnalysisModels.swift
        Hako/Features/VictoriaLogs/VictoriaLogsAnalysisClient.swift
        Hako/Features/VictoriaLogs/VictoriaLogsAnalysisCredentials.swift
      )
      vlogs_transport_sources=(ShareShared/HakoHTTPUserAgent.swift Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/FRP/FRPHTTPLineAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift)
      vlogs_store_sources=()
      vlogs_agent_sources=(
        Hako/Shared/Infrastructure/LanguageModel.swift Hako/Shared/Infrastructure/LanguageModelImages.swift Hako/Shared/Infrastructure/LanguageModelStreaming.swift
        Hako/Shared/Infrastructure/LanguageModelPresets.swift Hako/Shared/Infrastructure/LanguageModelAPIErrors.swift
        Hako/Shared/Infrastructure/AssistantToolCall.swift Hako/Shared/Infrastructure/AssistantStream.swift
        Hako/Shared/Infrastructure/AssistantComposerDraft.swift Hako/Shared/Infrastructure/AssistantConversationFiles.swift
        Hako/Shared/UI/AssistantHTML.swift Hako/Shared/UI/AssistantMarkdown.swift
        Hako/Shared/Infrastructure/AssistantContext.swift Hako/Shared/Infrastructure/AssistantSkills.swift Hako/Shared/Infrastructure/AssistantHarness.swift Hako/Shared/Infrastructure/AssistantChat.swift Hako/Features/VictoriaLogs/VictoriaLogsAgentModels.swift Hako/Features/VictoriaLogs/VictoriaLogsAgentTools.swift
        Hako/Features/VictoriaLogs/VictoriaLogsAgentPrivacy.swift
      )
      if [[ "$(uname -s)" == "Darwin" ]]; then
        vlogs_store_sources=(Hako/Features/VictoriaLogs/VictoriaLogsStore.swift Tests/Fixtures/VictoriaLogsUIContracts.swift)
      fi
      swiftc "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} "${vlogs_transport_sources[@]}" "${vlogs_model_sources[@]}" "${vlogs_agent_sources[@]}" "${vlogs_store_sources[@]}" Tests/Fixtures/ConnectionFRPStub.swift Tests/VictoriaLogsTests.swift Tests/VictoriaLogsUserAgentTests.swift Tests/VictoriaLogsFilterTests.swift Tests/VictoriaLogsAnalysisTests.swift Tests/VictoriaLogsAgentTests.swift -o "$test_output/hako-victoria-logs-tests"
      "$test_output/hako-victoria-logs-tests"
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -Xfrontend -enable-cross-import-overlays -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/vlogs-ios-modules" \
          "${route_sources[@]}" Hako/Shared/Infrastructure/SecureStorage.swift "${vlogs_transport_sources[@]}" "${vlogs_model_sources[@]}" "${vlogs_agent_sources[@]}" \
          Hako/Shared/Infrastructure/AssistantConversationHistory.swift Hako/Shared/Infrastructure/AssistantHistoryMessage.swift \
          Hako/Shared/UI/AssistantMessageViews.swift Hako/Shared/UI/AssistantToolViews.swift Hako/Shared/UI/AssistantHistorySheet.swift \
          Hako/Shared/UI/AssistantReplyView.swift Hako/Shared/UI/AssistantReplyChoices.swift Hako/Shared/UI/AssistantTableLayout.swift \
          Hako/Shared/UI/AssistantPreviewTabs.swift Hako/Shared/UI/AssistantConfirmedPreview.swift Hako/Shared/UI/AssistantPhotoPreview.swift \
          Hako/Shared/UI/ConversationScrollFollowing.swift Hako/App/Settings/LanguageModelSettingsSheet.swift \
          Hako/Features/VictoriaLogs/VictoriaLogsAgentSession.swift Hako/Features/VictoriaLogs/VictoriaLogsAgentSheet.swift \
          Hako/Shared/Infrastructure/HakoClipboard.swift Hako/Shared/Infrastructure/HakoConnectionHeader.swift \
          Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoFormTextInput.swift Hako/Shared/UI/SettingsSheet.swift Hako/Shared/UI/HakoDeleteConfirmation.swift \
          Hako/Shared/UI/HakoClipboardCopyButton.swift Hako/Shared/UI/HakoSecureTextBuffer.swift Hako/Shared/UI/HakoSecureTextEditor.swift \
          Hako/Shared/UI/HakoConnectionHTTPFields.swift Hako/Shared/UI/HakoRouteAuthenticationFields.swift Hako/Shared/UI/HakoUnderlineTabs.swift \
          Hako/Features/VictoriaLogs/VictoriaLogsStore.swift Hako/Features/VictoriaLogs/VictoriaLogsView.swift \
          Hako/Features/VictoriaLogs/VictoriaLogsAnalysisStore.swift Hako/Features/VictoriaLogs/VictoriaLogsAnalysisView.swift Hako/Features/VictoriaLogs/VictoriaLogsAnalysisChartView.swift \
          Hako/Features/VictoriaLogs/VictoriaLogsOverviewView.swift Hako/Features/VictoriaLogs/VictoriaLogsSearchTimelineView.swift \
          Hako/Features/VictoriaLogs/VictoriaLogsUserAgentsView.swift \
          Hako/Features/VictoriaLogs/VictoriaLogsDropdown.swift Hako/Features/VictoriaLogs/VictoriaLogsDetailView.swift Hako/Features/VictoriaLogs/VictoriaLogsSettingsView.swift \
          Hako/Features/VictoriaLogs/VictoriaLogsFilterButton.swift Hako/Features/VictoriaLogs/VictoriaLogsFilterChips.swift Hako/Features/VictoriaLogs/VictoriaLogsSourceButton.swift \
          Tests/Fixtures/VictoriaLogsUIContracts.swift
      fi
      ;;
    mihomo-groups)
      # Test Mihomo group editing
      swiftc Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoGroupModel.swift Tests/MihomoGroupTests.swift -o "$test_output/hako-mihomo-group-tests"
      "$test_output/hako-mihomo-group-tests"
      swiftc Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoGroupModel.swift Hako/Features/Mihomo/MihomoListenerModel.swift Hako/Features/Mihomo/MihomoListenerFileModel.swift Hako/Features/Mihomo/MihomoFileDifference.swift Tests/Fixtures/MihomoGroupEngineStub.swift Tests/MihomoListenerTests.swift -o "$test_output/hako-mihomo-listener-tests"
      "$test_output/hako-mihomo-listener-tests"
      if [[ "$(uname -s)" == "Darwin" || -n "${HAKO_IOS_SDK:-}" ]]; then
        ios_sdk="${HAKO_IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
        ios_resource_flags=()
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then ios_resource_flags=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
        swiftc -Xfrontend -enable-cross-import-overlays -swift-version 5 -typecheck -target arm64-apple-ios27.0 -sdk "$ios_sdk" ${ios_resource_flags[@]+"${ios_resource_flags[@]}"} -module-cache-path "$test_output/ios-modules" \
          Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift \
          Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoGroupModel.swift Hako/Features/Mihomo/MihomoListenerModel.swift \
          Hako/Features/Mihomo/MihomoRuleModel.swift Hako/Features/Mihomo/MihomoRuleVerification.swift Hako/Features/Mihomo/MihomoTrafficModel.swift Hako/Features/Mihomo/MihomoNodePresentation.swift \
          Hako/Features/Mihomo/MihomoTrendHistory.swift Hako/Features/Mihomo/MihomoStatisticsView.swift Hako/Shared/UI/HakoLabeledValue.swift \
          Hako/Features/Mihomo/MihomoView.swift \
          Hako/Features/Mihomo/MihomoConnectionsView.swift \
          Hako/Features/Mihomo/MihomoGroupEngine.swift Hako/Features/Mihomo/MihomoGroupWorkspace.swift \
          Hako/Features/Mihomo/MihomoStyle.swift Hako/Features/Mihomo/MihomoGroupViews.swift Hako/Features/Mihomo/MihomoRuleViews.swift \
          Hako/Features/Mihomo/MihomoListenerViews.swift Hako/Features/Mihomo/MihomoListenerFileModel.swift Hako/Features/Mihomo/MihomoListenerFileWorkspace.swift Hako/Features/Mihomo/MihomoFileDifference.swift Hako/Features/Mihomo/MihomoFileComparisonView.swift Hako/Features/Mihomo/MihomoConfigurationView.swift \
          Hako/Shared/UI/HakoStyle.swift Hako/Shared/UI/HakoActionButtonStyle.swift Hako/Shared/UI/HakoFormTextInput.swift \
          Hako/Shared/Infrastructure/HakoClipboard.swift Hako/Shared/UI/HakoClipboardCopyButton.swift \
          Hako/Shared/UI/HakoReorderRow.swift Hako/Shared/UI/SettingsSheet.swift Tests/Fixtures/MihomoUIHostContracts.swift
      fi
      ;;
    mihomo-rules)
      # Test Mihomo rule editing and verification
      swiftc Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoGroupModel.swift Hako/Features/Mihomo/MihomoRuleModel.swift Hako/Features/Mihomo/MihomoRuleVerification.swift Tests/MihomoRuleTests.swift -o "$test_output/hako-mihomo-rule-tests"
      "$test_output/hako-mihomo-rule-tests"
      ;;
    mihomo-rule-api)
      # Test Mihomo rule API verification
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/FRP/FRPHTTPLineAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoClient.swift Hako/Features/Mihomo/MihomoActions.swift Hako/Features/Mihomo/MihomoGroupModel.swift Hako/Features/Mihomo/MihomoRuleModel.swift Hako/Features/Mihomo/MihomoRuleVerification.swift Hako/Features/Mihomo/MihomoGroupOperations.swift Hako/Features/Mihomo/MihomoListenerModel.swift Hako/Features/Mihomo/MihomoListenerFileModel.swift Tests/Fixtures/MihomoGroupEngineStub.swift Tests/Fixtures/ConnectionFRPStub.swift Tests/MihomoRuleAPITests.swift -o "$test_output/hako-mihomo-rule-api-tests"
      "$test_output/hako-mihomo-rule-api-tests"
      ;;
    mihomo-group-api)
      # Test Mihomo group API verification
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/FRP/FRPHTTPLineAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoClient.swift Hako/Features/Mihomo/MihomoActions.swift Hako/Features/Mihomo/MihomoGroupModel.swift Hako/Features/Mihomo/MihomoRuleModel.swift Hako/Features/Mihomo/MihomoRuleVerification.swift Hako/Features/Mihomo/MihomoGroupOperations.swift Hako/Features/Mihomo/MihomoListenerModel.swift Hako/Features/Mihomo/MihomoListenerFileModel.swift Tests/Fixtures/MihomoGroupEngineStub.swift Tests/Fixtures/ConnectionFRPStub.swift Tests/MihomoGroupAPITests.swift -o "$test_output/hako-mihomo-group-api-tests"
      "$test_output/hako-mihomo-group-api-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/FRP/FRPHTTPLineAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoClient.swift Hako/Features/Mihomo/MihomoActions.swift Hako/Features/Mihomo/MihomoGroupModel.swift Hako/Features/Mihomo/MihomoRuleModel.swift Hako/Features/Mihomo/MihomoRuleVerification.swift Hako/Features/Mihomo/MihomoGroupOperations.swift Hako/Features/Mihomo/MihomoListenerModel.swift Hako/Features/Mihomo/MihomoListenerFileModel.swift Tests/Fixtures/MihomoGroupEngineStub.swift Tests/Fixtures/ConnectionFRPStub.swift Hako/Features/Mihomo/MihomoListenerFile.swift Tests/MihomoListenerFileAPITests.swift -o "$test_output/hako-mihomo-listener-file-api-tests"
      "$test_output/hako-mihomo-listener-file-api-tests"
      ;;
    mihomo)
      # Test Mihomo APIs and pinned connection policies
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/FRP/FRPHTTPLineAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoClient.swift Hako/Features/Mihomo/MihomoActions.swift Hako/Features/Mihomo/MihomoGroupModel.swift Hako/Features/Mihomo/MihomoTrafficModel.swift Hako/Features/Mihomo/MihomoNodePresentation.swift Hako/Features/Mihomo/MihomoCredentials.swift Hako/Features/Mihomo/MihomoPrivacy.swift Hako/Features/Mihomo/MihomoReadErrors.swift Hako/Features/Mihomo/MihomoResetSchedule.swift Hako/Features/Mihomo/MihomoSubscriptionUsage.swift Tests/Fixtures/ConnectionFRPStub.swift Tests/MihomoTests.swift Tests/MihomoTrafficTests.swift Tests/MihomoNodePresentationTests.swift -o "$test_output/hako-mihomo-tests"
      "$test_output/hako-mihomo-tests"
      ;;
    mihomo-trends)
      # Test Mihomo foreground traffic trends
      swiftc Hako/Shared/Infrastructure/Tokens/HakoRouteTokenVault.swift Hako/Features/Mihomo/MihomoProtocol.swift Hako/Features/Mihomo/MihomoTrendHistory.swift Tests/MihomoTrendTests.swift -o "$test_output/hako-mihomo-trend-tests"
      "$test_output/hako-mihomo-trend-tests"
      ;;
    qinglong)
      # Test Qinglong OpenAPI and connection policies
      swiftc ShareShared/HakoHTTPUserAgent.swift "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Qinglong/QinglongProtocol.swift Hako/Features/Qinglong/QinglongRefresh.swift Hako/Features/Qinglong/QinglongClient.swift Tests/QinglongTests.swift Tests/QinglongConnectionRoutingTests.swift Tests/Fixtures/ConnectionFRPStub.swift -o "$test_output/hako-qinglong-tests"
      "$test_output/hako-qinglong-tests"
      qinglong_typecheck_flags=(-target arm64-apple-macos14.0)
      qinglong_typecheck_sources=()
      if [[ -n "${HAKO_IOS_SDK:-}" ]]; then
        qinglong_typecheck_flags=(-target arm64-apple-ios27.0 -sdk "$HAKO_IOS_SDK" -Xfrontend -enable-cross-import-overlays)
        if [[ "${#route_storage_sources[@]}" -eq 0 ]]; then qinglong_typecheck_sources=(Hako/Shared/Infrastructure/SecureStorage.swift); fi
        if [[ -n "${HAKO_SWIFT_RESOURCES:-}" ]]; then qinglong_typecheck_flags+=(-resource-dir "$HAKO_SWIFT_RESOURCES"); fi
      fi
      swiftc ShareShared/HakoHTTPUserAgent.swift ${qinglong_typecheck_sources[@]+"${qinglong_typecheck_sources[@]}"} "${route_sources[@]}" ${route_storage_sources[@]+"${route_storage_sources[@]}"} Hako/Shared/FRP/FRPHTTPAccess.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift "${qinglong_typecheck_flags[@]}" -typecheck Hako/Features/Qinglong/QinglongProtocol.swift Hako/Features/Qinglong/QinglongRefresh.swift Hako/Features/Qinglong/QinglongClient.swift Hako/Shared/Network/LocalNetworkService.swift Hako/Features/Qinglong/QinglongStore.swift Tests/Fixtures/HakoFRPServiceStub.swift
      ;;
    ecs)
      # Test ECS API signing, snapshots and terminal protocol
      swiftc Hako/Features/CloudServers/ECSModels.swift Hako/Features/CloudServers/ECSNetworkModels.swift Tests/ECSNetworkTests.swift -o "$test_output/hako-ecs-network-tests"
      "$test_output/hako-ecs-network-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 -typecheck Hako/Features/CloudServers/ECSModels.swift Hako/Features/CloudServers/ECSRPC.swift Hako/Features/CloudServers/ECSKeychain.swift Hako/Features/CloudServers/ECSStore.swift Hako/Features/CloudServers/ECSTerminalProtocol.swift Hako/Shared/Terminal/HakoTerminalDisplay.swift Hako/Features/CloudServers/ECSTerminalData.swift
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 Hako/Features/CloudServers/ECSModels.swift Hako/Features/CloudServers/ECSRPC.swift Hako/Features/CloudServers/ECSTerminalProtocol.swift Hako/Shared/Terminal/HakoTerminalDisplay.swift Tests/ECSTests.swift -o "$test_output/hako-ecs-tests"
      "$test_output/hako-ecs-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift -target arm64-apple-macos14.0 Hako/Features/CloudServers/ECSModels.swift Hako/Features/CloudServers/ECSRPC.swift Hako/Features/CloudServers/ECSKeychain.swift Hako/Features/CloudServers/ECSStore.swift Tests/ECSLoadingTests.swift -o "$test_output/hako-ecs-loading-tests"
      "$test_output/hako-ecs-loading-tests"
      ;;
    crypto)
      # Test private asset records and daily sync policy
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Features/Crypto/CryptoModels.swift Tests/CryptoModelsTests.swift -o "$test_output/hako-crypto-model-tests"
      "$test_output/hako-crypto-model-tests"
      swiftc Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Features/Crypto/CryptoModels.swift Hako/Features/Crypto/CryptoChainHoldings.swift Tests/CryptoChainHoldingsTests.swift -o "$test_output/hako-crypto-chain-holdings-tests"
      "$test_output/hako-crypto-chain-holdings-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Features/Crypto/CryptoModels.swift Hako/Features/Crypto/CryptoCredential.swift Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoTokens.swift Hako/Shared/Infrastructure/Tokens/HakoTokenMetadata.swift Hako/Features/Crypto/CryptoClient.swift Hako/Features/Crypto/CryptoChainClient.swift Tests/CryptoChainTests.swift -o "$test_output/hako-crypto-chain-tests"
      "$test_output/hako-crypto-chain-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Shared/GitHub/GitHubRepository.swift Hako/Features/Crypto/CryptoModels.swift Hako/Features/Crypto/CryptoChainHoldings.swift Hako/Features/Crypto/CryptoCredential.swift Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoTokens.swift Hako/Shared/Infrastructure/Tokens/HakoTokenMetadata.swift Hako/Features/Crypto/CryptoClient.swift Hako/Features/Crypto/CryptoChainClient.swift Hako/Features/Crypto/CryptoHistory.swift Hako/Features/Crypto/CryptoFundingRates.swift Hako/Features/Crypto/CryptoGitHubTarget.swift Hako/Features/Crypto/CryptoGitHubRepository.swift Hako/Features/Crypto/CryptoStore.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Tests/CryptoStoreTests.swift -o "$test_output/hako-crypto-store-tests"
      "$test_output/hako-crypto-store-tests"
      swiftc ShareShared/HakoHTTPUserAgent.swift Hako/Shared/Infrastructure/ExecutionDiagnostics.swift Hako/Shared/Infrastructure/Logging/HakoLog.swift Hako/Shared/Infrastructure/HakoError.swift Hako/Shared/Infrastructure/CSV.swift Hako/Shared/Infrastructure/MarketAPIUsage.swift Hako/Shared/Infrastructure/HTTPTransport.swift Hako/Shared/Infrastructure/SecureStorage.swift Hako/Features/Crypto/CryptoModels.swift Hako/Features/Crypto/CryptoCredential.swift Hako/Shared/Infrastructure/Tokens/HakoTokenVault.swift Hako/Shared/Infrastructure/Tokens/HakoTokens.swift Hako/Shared/Infrastructure/Tokens/HakoTokenMetadata.swift Hako/Features/Crypto/CryptoClient.swift Hako/Features/Crypto/CryptoFundingRates.swift Hako/Features/Crypto/CryptoHistory.swift Tests/CryptoFundingRatesTests.swift -o "$test_output/hako-crypto-funding-tests"
      "$test_output/hako-crypto-funding-tests"
      ;;
  esac
}

if [[ "$selection" == all ]]; then
  for group in "${groups[@]}"; do (run_group "$group"); done
else
  (run_group "$selection")
fi
