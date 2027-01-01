// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get markdownImagesTitle => 'Markdown 外部图片';

  @override
  String get markdownImagesAsk => '每次询问';

  @override
  String get markdownImagesTrusted => '仅自动加载已允许的网站';

  @override
  String get markdownImagesDisabled => '禁用';

  @override
  String get markdownImagesPrivacy => '加载时会向该网站发送你的 IP 地址和请求网址。';

  @override
  String get markdownImagesOnce => '仅加载一次';

  @override
  String get markdownImagesAlways => '始终允许此网站并启用自动加载';

  @override
  String get markdownImagesError => '无法加载图片';

  @override
  String get previousOwnMessage => '跳到我的上一条消息';

  @override
  String get nextOwnMessage => '跳到我的下一条消息';

  @override
  String get jumpToTop => '回到顶部';

  @override
  String get jumpToBottom => '跳到底部';

  @override
  String get notifyGoalProgress => '中间回复 · 目标进行中';

  @override
  String get notifyGoalComplete => '目标已达成';

  @override
  String get notifyGoalBlocked => '需要处理才能继续';

  @override
  String get notifyGoalBudgetLimited => '已停止：达到令牌预算';

  @override
  String get notifyGoalUsageLimited => '已停止：达到使用上限';

  @override
  String get appTitle => 'Sozoro';

  @override
  String get projects => '多项目';

  @override
  String get manageProjects => '管理';

  @override
  String get createProject => '创建多项目';

  @override
  String get editProject => '编辑多项目';

  @override
  String get projectName => '多项目名称';

  @override
  String get sourceFolders => '源文件夹';

  @override
  String get primary => '主文件夹';

  @override
  String get makePrimary => '设为主文件夹';

  @override
  String get removeFolder => '移除文件夹';

  @override
  String get addFolder => '添加文件夹';

  @override
  String get removeWorkspaceProject => '移除多项目';

  @override
  String get noProjectsYet => '还没有多项目';

  @override
  String get unavailable => '不可用';

  @override
  String get cancel => '取消';

  @override
  String get save => '保存';

  @override
  String get delete => '删除';

  @override
  String get remove => '移除';

  @override
  String get removeProjectTitle => '移除项目';

  @override
  String removeProjectConfirm(Object name) {
    return '要从最近项目中移除“$name”吗？';
  }

  @override
  String get rename => '重命名';

  @override
  String get renameSession => '重命名会话';

  @override
  String get unnamedSession => '未命名';

  @override
  String get pin => '置顶会话';

  @override
  String get unpin => '取消置顶会话';

  @override
  String get pinProject => '置顶项目';

  @override
  String get unpinProject => '取消置顶项目';

  @override
  String get sessionNameHint => '会话名称';

  @override
  String get clearName => '清除名称';

  @override
  String get connect => '连接';

  @override
  String get protocolIncompatibleTitle => 'App 与 Bridge 版本不兼容';

  @override
  String get protocolUpdateAppBody => '请从原安装来源更新 Sozoro，然后重新连接。';

  @override
  String get bridgeAuthRequiredTitle => '连接需要 API 密钥';

  @override
  String bridgeAuthRequiredBody(String host) {
    return '连接 $host 需要 API 密钥。请使用代码连接，或在要连接的 Mac 或 PC 上执行下面的命令，然后在应用内扫描显示的二维码。';
  }

  @override
  String get machineApiKeyRequired => '需要 API 密钥。请重新扫描 Bridge 二维码';

  @override
  String get bridgeAuthEnterApiKey => '输入 API 密钥';

  @override
  String get protocolUpdateBridgeBody => '请将 Bridge 更新到兼容版本，然后重新连接。';

  @override
  String get protocolUpdateBothBody =>
      '协议信息无效或不完整。请同时更新 Sozoro 和 Bridge 后再重新连接。';

  @override
  String protocolRangeDetails(
    int appMin,
    int appMax,
    int bridgeMin,
    int bridgeMax,
  ) {
    return 'App 协议 $appMin–$appMax；Bridge 协议 $bridgeMin–$bridgeMax';
  }

  @override
  String toolSuggestionTitle(Object toolName) {
    return '将 $toolName 添加到 Codex？';
  }

  @override
  String toolSuggestionInstall(Object toolName) {
    return '安装 $toolName';
  }

  @override
  String get toolSuggestionInstalling => '正在安装…';

  @override
  String get toolSuggestionNotNow => '暂不安装';

  @override
  String get toolSuggestionAuthDescription => '连接所需的应用，完成后请确认。';

  @override
  String toolSuggestionConnect(Object appName) {
    return '连接 $appName';
  }

  @override
  String get toolSuggestionComplete => '连接已完成';

  @override
  String get toolSuggestionFailed => '安装失败';

  @override
  String get toolSuggestionOpenFailed => '无法打开连接页面。';

  @override
  String get copy => '复制';

  @override
  String get copyEntireMessage => '复制整条消息';

  @override
  String get markdownLinkOpenFailed => '无法打开此链接。';

  @override
  String get markdownLinkUnsupported => '不支持此类型的链接。';

  @override
  String get markdownFileUnavailable => '无法在此处预览此文件。';

  @override
  String get filePreviewShowSource => '查看源代码';

  @override
  String get filePreviewShowPreview => '显示预览';

  @override
  String get mermaidDiagram => 'Mermaid 图表';

  @override
  String get filePreviewRenderedHtml => 'HTML 渲染预览';

  @override
  String get filePreviewMediaUnavailable => '无法在此处播放此媒体文件。';

  @override
  String get filePreviewMediaLoadFailed => '无法加载媒体文件。';

  @override
  String get filePreviewPlay => '播放';

  @override
  String get filePreviewPause => '暂停';

  @override
  String get filePreviewRewind10 => '后退10秒';

  @override
  String get filePreviewForward10 => '前进10秒';

  @override
  String get filePreviewPlaybackSpeed => '播放速度';

  @override
  String get filePreviewMute => '静音';

  @override
  String get filePreviewUnmute => '取消静音';

  @override
  String get filePreviewVolume => '音量';

  @override
  String get filePreviewFullscreen => '进入全屏';

  @override
  String get filePreviewExitFullscreen => '退出全屏';

  @override
  String get fileTransferShareOrSave => '分享或保存';

  @override
  String get fileUploadTitle => '上传文件';

  @override
  String get fileUploadAction => '上传';

  @override
  String get fileUploadDestination => '目标位置';

  @override
  String get fileUploadConflictLabel => '存在同名文件时';

  @override
  String get fileUploadKeepBoth => '保留两者';

  @override
  String get fileUploadReplace => '替换';

  @override
  String get fileUploadSkip => '跳过';

  @override
  String get fileUploadPreparing => '正在准备…';

  @override
  String get fileUploadUploading => '正在上传…';

  @override
  String get fileUploadFinalizing => '正在验证…';

  @override
  String get fileUploadComplete => '上传完成';

  @override
  String get fileUploadSkipped => '已跳过';

  @override
  String get fileUploadTooMany => '一次最多可上传20个文件。';

  @override
  String get fileUploadTotalTooLarge => '所选文件超过1 GB总大小限制。';

  @override
  String get fileUploadSelectionFailed => '无法打开所选文件。';

  @override
  String get fileUploadFileTooLarge => '每个文件不得超过512 MB。';

  @override
  String get fileUploadErrorNotAllowed => '不允许上传到当前文件夹或使用此文件名。';

  @override
  String get fileUploadErrorTooLarge => '此文件超过Bridge上传大小限制。';

  @override
  String get fileUploadErrorUnavailable => '文件上传不可用。请更新或重启Bridge。';

  @override
  String get fileUploadErrorBridgeUpdate => '请更新Bridge以上传文件。';

  @override
  String get fileUploadErrorFailed => '无法上传文件。';

  @override
  String get fileTransferPreparing => '正在准备下载…';

  @override
  String get fileTransferDownloading => '正在下载…';

  @override
  String get fileTransferOpeningShareSheet => '正在打开分享菜单…';

  @override
  String get fileTransferErrorNotAllowed => '此文件不在允许的文件夹中或不允许访问。';

  @override
  String get fileTransferErrorNotFound => '文件已不存在。';

  @override
  String get fileTransferErrorNotFile => '只能下载普通文件。';

  @override
  String get fileTransferErrorTooLarge => '此文件超过 Bridge 的下载大小限制。';

  @override
  String get fileTransferErrorUnavailable => '文件下载不可用。请更新或重启 Bridge。';

  @override
  String get fileTransferErrorBridgeUpdate => '请更新 Bridge 后再下载文件。';

  @override
  String get fileTransferErrorFailed => '无法下载文件。';

  @override
  String get fileTransferErrorShareFailed => '无法打开系统分享菜单。';

  @override
  String get copied => '已复制';

  @override
  String get copiedToClipboard => '已复制到剪贴板';

  @override
  String get lineCopied => '已复制此行';

  @override
  String get start => '开始';

  @override
  String get stop => '停止';

  @override
  String get send => '发送';

  @override
  String get settings => '设置';

  @override
  String get gallery => '图库';

  @override
  String get git => 'Git';

  @override
  String get explorer => '资源管理器';

  @override
  String get gitUnavailableTip => '未检测到 Git — Git 功能不可用';

  @override
  String get gitUnavailableTitle => 'Git 不可用';

  @override
  String get gitUnavailableHint => '此项目无法使用 Git 功能';

  @override
  String get autoModeFallbackDefaultTip =>
      '当前环境不支持 Auto mode，已切换为 Default mode';

  @override
  String galleryWithCount(int count) {
    return '图库 ($count)';
  }

  @override
  String get disconnect => '断开连接';

  @override
  String get back => '返回';

  @override
  String get next => '下一步';

  @override
  String get done => '完成';

  @override
  String get skip => '跳过';

  @override
  String get edit => '编辑';

  @override
  String get share => '分享';

  @override
  String get all => '全部';

  @override
  String get none => '无';

  @override
  String get dismissKeyboard => '收起键盘';

  @override
  String get serverUnreachable => '无法连接服务器';

  @override
  String get serverUnreachableBody => '无法访问 Mac 或 PC：';

  @override
  String get setupSteps => '设置步骤：';

  @override
  String get setupStep1Title => '在 Mac / PC 上启动 Bridge';

  @override
  String get setupStep1Command => 'npx --yes sozoro-bridge@latest';

  @override
  String get setupStep2Title => '如需常驻运行，请注册为服务';

  @override
  String get setupStep2Command => 'npx --yes sozoro-bridge@1 setup';

  @override
  String get setupNetworkHint => '请确认两台设备位于同一网络中（或使用 Tailscale）。';

  @override
  String get connectAnyway => '仍然连接';

  @override
  String get stopSession => '停止会话';

  @override
  String get stopSessionConfirm => '要停止此会话吗？Claude 进程将被终止。';

  @override
  String get startNewWithSameSettings => '使用相同设置新建';

  @override
  String get copyResumeCommand => '复制恢复命令';

  @override
  String get copyResumeCommandSubtitle => '交接到 macOS / Linux';

  @override
  String get resumeCommandCopied => '恢复命令已复制';

  @override
  String get editSettingsThenStart => '先修改设置再开始';

  @override
  String get serverRequiresApiKey => '此服务器需要 API 密钥';

  @override
  String get bridgeServerUpdated => 'Bridge 服务已更新';

  @override
  String get bridgeUpdateStarted => '正在更新 Bridge。将关闭此连接并返回 Mac / PC 列表。';

  @override
  String get bridgeUpdateReconnectHint => 'Bridge 已更新。请从 Mac / PC 列表重新连接。';

  @override
  String get failedToUpdateServer => '更新服务器失败';

  @override
  String get bridgeServerStarted => 'Bridge 服务已启动';

  @override
  String get failedToStartServer => '启动服务器失败';

  @override
  String get bridgeServerStopped => 'Bridge 服务已停止';

  @override
  String get failedToStopServer => '停止服务器失败';

  @override
  String get sshPassword => 'SSH 密码';

  @override
  String sshPasswordPrompt(String machineName) {
    return '请输入 $machineName 的 SSH 密码';
  }

  @override
  String get password => '密码';

  @override
  String get machineDeviceKindLabel => '图标';

  @override
  String get machineDeviceKindLaptop => '笔记本';

  @override
  String get machineDeviceKindDesktop => '台式机';

  @override
  String get machineDeviceKindServer => '服务器';

  @override
  String get machineEditAddTitle => '添加 Mac / PC';

  @override
  String get machineEditEditTitle => '编辑 Mac / PC';

  @override
  String get machineEditDismissKeyboardTooltip => '收起键盘';

  @override
  String get machineEditBasicInfo => '基本信息';

  @override
  String get machineEditName => '名称';

  @override
  String get machineEditNameHint => 'Home Mac';

  @override
  String get machineEditHostLabel => 'Host（IP 或主机名）';

  @override
  String get machineEditHostHint => '100.64.1.2';

  @override
  String get machineEditPort => 'Port';

  @override
  String get machineEditBridgePortHint => '8765';

  @override
  String get machineEditApiKey => 'API Key';

  @override
  String get machineEditOptional => '可选';

  @override
  String get machineEditUseSecureConnection => '使用安全连接';

  @override
  String get machineEditUseSecureConnectionSubtitle =>
      '使用 WSS 连接，并用 HTTPS 进行健康检查';

  @override
  String get machineEditConnectionMode => '连接方式';

  @override
  String get machineEditConnectionModeAutomatic => '自动（推荐）';

  @override
  String get machineEditConnectionModeAutomaticSubtitle =>
      '不发送凭据进行检查，优先使用 HTTPS 自动连接';

  @override
  String get machineEditConnectionModeAutomaticSshSubtitle =>
      '在 SSH 隧道内使用 WS；通信由 SSH 连接加密';

  @override
  String get machineEditConnectionModeSecureOnly => '仅安全连接（WSS）';

  @override
  String get machineEditConnectionModeSecureOnlySubtitle =>
      '强制使用 TLS，绝不自动降级到 WS';

  @override
  String get machineEditConnectionModeStandardOnly => '标准（WS）';

  @override
  String get machineEditConnectionModeStandardOnlySubtitle =>
      '请仅在本地网络或 Tailscale 等 VPN 中使用';

  @override
  String get machineErrorBridgeNotFound =>
      '找不到 Mac 或 PC。请确认 Bridge 正在运行，且此设备已连接到同一网络或 VPN。';

  @override
  String get machineErrorSecureConnectionUnavailable =>
      '无法建立安全连接。请检查 TLS 设置，或仅在确定需要时明确选择“标准（WS）”。';

  @override
  String get machineAutomaticWsApiKeyWarningTitle => '检测到标准连接（WS）';

  @override
  String get machineAutomaticWsApiKeyWarningBody =>
      '此 WS 连接未加密。网络中的其他人可能查看或篡改聊天和代码。连接旧版 Bridge 时，API 密钥也会以明文发送。请仅在可信网络或 VPN 中继续。';

  @override
  String get machineAutomaticWsApiKeyWarningConnect => '使用 WS 连接';

  @override
  String get externalConnectTitle => '要连接到这台 Mac / PC 吗？';

  @override
  String get externalConnectFromLink =>
      '在 Sozoro 之外打开的链接请求连接到下面的地址。仅当链接是你自己打开的且来源可信时才继续。';

  @override
  String get externalConnectTransportPlain => 'WS（未加密）';

  @override
  String get externalConnectIncludesApiKey => '链接中包含 API 密钥，它将为这台 Mac / PC 保存。';

  @override
  String get externalConnectConsequence =>
      'Sozoro 将断开当前连接并连接到这里。这台 Mac / PC 会保存到列表中，并成为之后自动重新连接的目标。';

  @override
  String externalConnectSavedMachine(String name) {
    return '这是你已保存的 Mac / PC“$name”。';
  }

  @override
  String externalConnectKeepsTransport(String name) {
    return '链接要求使用未加密的连接（WS）。将继续使用为“$name”保存的连接设置。';
  }

  @override
  String externalConnectKeepsApiKey(String name) {
    return '链接中的 API 密钥与为“$name”保存的密钥不同。将继续使用已保存的密钥。';
  }

  @override
  String get externalConnectRepairHint =>
      '如需使用链接中的密钥，请用 Sozoro 内的扫描器扫描配对二维码，或编辑已保存的 Mac / PC。';

  @override
  String get externalConnectReplaceKey => '替换已保存的密钥';

  @override
  String get externalConnectReplaceKeyTitle => '要替换已保存的 API 密钥吗？';

  @override
  String externalConnectReplaceKeyBody(String name) {
    return '为“$name”保存的 API 密钥将被替换为链接中的密钥。仅当你已在那台 Mac / PC 上更改密钥时才这样做。';
  }

  @override
  String get machineErrorSshHostKeyUnverified => 'SSH 主机密钥尚未确认。请连接以进行验证。';

  @override
  String get machineErrorSshHostKeyChanged => 'SSH 主机密钥已更改，已阻止连接。';

  @override
  String get sshHostKeyUnknownTitle => '验证此 SSH 服务器';

  @override
  String sshHostKeyUnknownBody(String host) {
    return '这是首次通过 SSH 连接到 $host。继续之前，请确认此指纹与服务器上的指纹一致。尚未发送密码或密钥。';
  }

  @override
  String get sshHostKeyTypeLabel => '密钥类型';

  @override
  String get sshHostKeyFingerprintLabel => '指纹';

  @override
  String get sshHostKeyCompareHint => '在服务器上运行以下命令即可核对：';

  @override
  String get sshHostKeyTrust => '信任并继续';

  @override
  String get sshHostKeyChangedTitle => 'SSH 主机密钥已更改';

  @override
  String sshHostKeyChangedBody(String host) {
    return '$host 提供的密钥与之前保存的不同。连接可能被拦截，或者服务器已重新安装。未向该服务器发送任何内容。';
  }

  @override
  String get sshHostKeySavedLabel => '已保存的指纹';

  @override
  String get sshHostKeyPresentedLabel => '服务器提供的指纹';

  @override
  String get sshHostKeyChangedHint =>
      '如果确定服务器的密钥已更换，请在此 Mac 或 PC 的 SSH 设置中移除已保存的主机密钥，然后重新连接。';

  @override
  String sshHostKeyRemove(String host) {
    return '移除 $host 的已保存主机密钥';
  }

  @override
  String get sshHostKeyRemoveTitle => '移除已保存的主机密钥？';

  @override
  String sshHostKeyRemoveBody(String host) {
    return '将移除为 $host 保存的密钥。下次连接时会再次要求你验证服务器。';
  }

  @override
  String get sshHostKeyRemoved => '已移除保存的主机密钥';

  @override
  String get machineEditSshConfiguration => 'SSH 设置';

  @override
  String get machineEditEnableSshRemoteStartup => '启用 SSH 远程启动';

  @override
  String get machineEditEnableSshRemoteStartupSubtitle =>
      '离线时远程启动 Bridge Server';

  @override
  String get machineEditSshUsername => 'SSH Username';

  @override
  String get machineEditSshUsernameHint => 'myuser';

  @override
  String get machineEditSshPort => 'SSH Port';

  @override
  String get machineEditSshPortHint => '22';

  @override
  String get machineEditTargetAuthentication => '目标认证';

  @override
  String get machineEditPrivateKey => 'Private Key';

  @override
  String get machineEditSshPrivateKeyPem => 'SSH Private Key (PEM)';

  @override
  String get machineEditOpenSshPrivateKeyHint =>
      '-----BEGIN OPENSSH PRIVATE KEY-----';

  @override
  String get machineEditSavedPrivateKeyIndicator =>
      'Private Key 已保存。输入新内容会替换它。';

  @override
  String get machineEditUseSshJumpHost => '使用 SSH Jump Host';

  @override
  String get machineEditUseSshJumpHostSubtitle => '通过 bastion 或中间 SSH 主机连接';

  @override
  String get machineEditSshJumpHost => 'SSH Jump Host';

  @override
  String get machineEditJumpHost => 'Jump Host';

  @override
  String get machineEditJumpHostHint => 'bastion.example.com';

  @override
  String get machineEditJumpPort => 'Jump Port';

  @override
  String get machineEditJumpUsername => 'Jump Username';

  @override
  String get machineEditJumpUsernameHint => '留空则使用 SSH Username';

  @override
  String get machineEditJumpHostAuthentication => 'Jump Host 认证';

  @override
  String get machineEditJumpHostAuthenticationSubtitle => '留空则复用目标 SSH 认证信息';

  @override
  String get machineEditJumpPassword => 'Jump Password';

  @override
  String get machineEditSavedJumpHostPasswordIndicator =>
      'Jump Host 密码已保存。输入新内容会替换它。';

  @override
  String get machineEditJumpPrivateKeyPem => 'Jump Private Key (PEM)';

  @override
  String get machineEditSavedJumpHostPrivateKeyIndicator =>
      'Jump Host Private Key 已保存。输入新内容会替换它。';

  @override
  String get machineEditTesting => '正在测试...';

  @override
  String get machineEditTestConnection => '测试连接';

  @override
  String get machineEditConnectionSuccessful => '连接成功';

  @override
  String get machineEditFillSshCredentials => '请输入 SSH 认证信息';

  @override
  String get machineEditAddAndConnect => '添加并连接';

  @override
  String get deleteMachine => '删除 Mac / PC';

  @override
  String deleteMachineConfirm(String displayName) {
    return '要删除“$displayName”吗？这会移除所有已保存的凭据。';
  }

  @override
  String get connectToBridgeServer => '连接到 Mac 或 PC';

  @override
  String get orConnectManually => '或手动连接';

  @override
  String get serverUrl => '服务器 URL';

  @override
  String get serverUrlHint => 'ws://<host-ip>:8765';

  @override
  String get apiKeyOptional => 'API 密钥（可选）';

  @override
  String get apiKeyHint => '如果没有认证可留空';

  @override
  String get scanQrCode => '扫描二维码';

  @override
  String get setupGuide => '设置指南';

  @override
  String get showSessions => '显示左侧面板';

  @override
  String get hideSessions => '隐藏左侧面板';

  @override
  String get workspaceLandingSelectSessionMessage => '请在左侧面板中选择一个会话。';

  @override
  String get workspaceLandingCreateSessionMessage => '请从左侧面板中的 New 创建一个会话。';

  @override
  String get workspaceLandingDisconnectedMessage =>
      '尚未连接 Mac 或 PC。请从左侧面板进行连接，或打开设置指南进行配置。';

  @override
  String get running => '进行中';

  @override
  String get recentSessions => '最近会话';

  @override
  String get search => '搜索';

  @override
  String get searchSessions => '搜索会话...';

  @override
  String get sessionDisplayModeFirst => '开头';

  @override
  String get sessionDisplayModeLast => '结尾';

  @override
  String get sessionDisplayModeSummary => '摘要';

  @override
  String get allAiTools => '全部 AI 工具';

  @override
  String get allProjects => '全部项目';

  @override
  String get named => '已命名';

  @override
  String get machines => 'Mac / PC';

  @override
  String get refreshStatus => '刷新状态';

  @override
  String get add => '添加';

  @override
  String get noSavedMachinesDescription =>
      '还没有已保存的 Mac / PC。\n添加后即可快速连接或远程启动 Bridge。';

  @override
  String get readyToStart => '准备就绪';

  @override
  String get readyToStartDescription => '点击 + 按钮创建新会话，并开始用 Claude 编码。';

  @override
  String get newSession => '新建会话';

  @override
  String get neverConnected => '从未连接';

  @override
  String get justNow => '刚刚';

  @override
  String minutesAgo(int minutes) {
    return '$minutes 分钟前';
  }

  @override
  String hoursAgo(int hours) {
    return '$hours 小时前';
  }

  @override
  String daysAgo(int days) {
    return '$days 天前';
  }

  @override
  String get unfavorite => '取消收藏';

  @override
  String get favorite => '收藏';

  @override
  String get updateBridge => '更新 Bridge';

  @override
  String get bridgeIsUpToDate => 'Bridge 已是最新';

  @override
  String get bridgeUpdateAvailable => '有可用更新';

  @override
  String get bridgeUpdateRequiresSetup => '需要 SSH 和 Bridge 自动启动设置';

  @override
  String get bridgeVersionUnknown => '无法确认 Bridge 版本';

  @override
  String bridgeVersionCurrentExpected(String current, String expected) {
    return '当前 v$current，推荐 v$expected 以上';
  }

  @override
  String bridgeVersionCurrentLatest(String current, String latest) {
    return '当前 v$current，最新版 v$latest';
  }

  @override
  String get bridgeLatestVersionChecking => '正在检查 Bridge 最新版本...';

  @override
  String get bridgeLatestVersionUnavailable => '无法检查 Bridge 最新版本';

  @override
  String get bridgeLatestVersionRetry => '重新检查最新版本';

  @override
  String get bridgeUpdateSetupTitle => '准备 Bridge 更新';

  @override
  String get bridgeUpdateSetupDescription =>
      '要在这台 Mac 或 PC 上使用 Bridge 更新功能，需要启用 SSH 连接并完成 Bridge 自动启动设置。';

  @override
  String get bridgeUpdateSetupEnableSsh => '在 Bridge 连接设置中启用 SSH。';

  @override
  String get bridgeUpdateSetupRunCommand => '在目标 Mac 或 PC 上运行设置命令。';

  @override
  String get bridgeUpdateSetupCommand => 'npx sozoro-bridge@1 setup';

  @override
  String get bridgeUpdateFromDesktopApp => '在 Mac 上的 Sozoro 中重启即可更新';

  @override
  String get bridgeUpdateRestartHere => '在“这台 Mac 的 Bridge”中重启即可更新';

  @override
  String bridgeUpdateVersionRestartHint(String current, String target) {
    return 'v$current → v$target（重启即可更新）';
  }

  @override
  String bridgeUpdateVersionManualRestartHint(String current, String target) {
    return 'v$current → v$target（手动重启即可更新）';
  }

  @override
  String bridgeUpdateShortRestartHint(String version) {
    return '有 v$version 可用 · 重启即可更新';
  }

  @override
  String get bridgeUpdateDesktopTitle => '从桌面版更新';

  @override
  String get bridgeUpdateDesktopDescription =>
      '此 Bridge 由 Mac 上的 Sozoro 启动。在那里重启即可更新到最新版。';

  @override
  String get bridgeUpdateDesktopStepOpen => '在运行 Bridge 的 Mac 上打开 Sozoro。';

  @override
  String get bridgeUpdateDesktopStepRestart =>
      '在设置中打开“这台 Mac 的 Bridge”，然后点按“重启”。';

  @override
  String get bridgeUpdateDesktopNoSetup =>
      '请不要为此 Bridge 运行设置命令，否则会在同一端口再启动一个 Bridge。';

  @override
  String get bridgeUpdateSetupDesktopNote =>
      '如果 Bridge 是由 Mac 上的 Sozoro（桌面版）启动的，则无需这些准备。请不要运行设置命令，在 Mac 应用的“这台 Mac 的 Bridge”中重启即可更新。';

  @override
  String get stopServer => '停止服务器';

  @override
  String get update => '更新';

  @override
  String get download => '下载';

  @override
  String appUpdateAvailable(String version) {
    return 'v$version 可用';
  }

  @override
  String get macosNativeAppBannerTitle => '建议使用 macOS 原生版';

  @override
  String get macosNativeAppBannerSubtitle =>
      '在 Mac 上，Sozoro 原生桌面版针对 macOS 做了优化。可前往 sozoro.k9i.app/mac 下载。';

  @override
  String get openGitHubReleases => '打开 GitHub Releases';

  @override
  String get macosNativeAppSettingsTitle => 'macOS 原生版';

  @override
  String get macosNativeAppSettingsSubtitle => '在 Mac 上推荐使用针对 macOS 优化的原生版。';

  @override
  String get supportBannerTitle => '如果 Sozoro 对你有帮助';

  @override
  String get supportBannerSubtitle => '你的支持可以帮助持续开发。';

  @override
  String get supportBannerAction => '查看支持';

  @override
  String get offline => '离线';

  @override
  String get unreachable => '不可达';

  @override
  String get checking => '检查中...';

  @override
  String get recentProjects => '最近项目';

  @override
  String get orEnterPath => '或输入路径';

  @override
  String get projectPath => '项目路径';

  @override
  String get projectPathHint => '/path/to/your/project';

  @override
  String get permission => '权限';

  @override
  String get approval => '审批';

  @override
  String get restart => '重启';

  @override
  String get worktree => '工作树';

  @override
  String get advanced => '高级';

  @override
  String get modelOptional => '模型（可选）';

  @override
  String get effort => 'Effort';

  @override
  String get defaultLabel => '默认';

  @override
  String get codexProfilePrecedenceNote =>
      '如果所选 profile 定义了相同设置，则 profile 设置会优先于下方选项。';

  @override
  String get maxTurns => '最大轮数';

  @override
  String get maxTurnsHint => '例如：8';

  @override
  String get maxTurnsError => '必须输入大于 0 的整数';

  @override
  String get maxBudgetUsd => '最大预算（USD）';

  @override
  String get maxBudgetHint => '例如：1.00';

  @override
  String get maxBudgetError => '必须输入大于等于 0 的数字';

  @override
  String get fallbackModel => '回退模型';

  @override
  String get forkSessionOnResume => '恢复时分叉会话';

  @override
  String get persistSessionHistory => '保留会话历史';

  @override
  String get model => '模型';

  @override
  String get sandbox => '沙箱';

  @override
  String get reasoning => 'Reasoning';

  @override
  String get webSearch => 'Web Search';

  @override
  String get networkAccess => '网络访问';

  @override
  String get additionalWritableRootsTitle => '额外可用文件夹';

  @override
  String get additionalWritableRootsDescription =>
      '此会话会在 Codex config.toml 的 writable_roots 之外追加这些文件夹。';

  @override
  String get additionalWritableRootsTooltip =>
      '当这个 Codex 会话除了当前项目外还需要读取或编辑其他项目文件时使用。';

  @override
  String get additionalWritableRootsSuggestions => '最近项目';

  @override
  String get addDirectory => '添加文件夹';

  @override
  String get directoryPath => '文件夹路径';

  @override
  String get directoryPathOutsideAllowedRoots => '文件夹路径不在允许的范围内';

  @override
  String get browseDirectory => '浏览文件夹';

  @override
  String get selectDirectory => '选择';

  @override
  String get noSubdirectories => '没有子文件夹';

  @override
  String get directoryBrowserRoots => '允许的文件夹';

  @override
  String get directoryBrowserFilterHint => '筛选文件夹';

  @override
  String get directoryBrowserNoMatches => '没有匹配的文件夹';

  @override
  String get directoryBrowserBridgeUpdateRequired =>
      '此功能需要较新版本的 Bridge Server。请更新 Bridge 后重试。';

  @override
  String get worktreeNew => '新建';

  @override
  String worktreeExisting(int count) {
    return '已有 ($count)';
  }

  @override
  String get branchOptional => '分支（可选）';

  @override
  String get branchHint => 'feature/...';

  @override
  String get noExistingWorktrees => '没有现有 worktree';

  @override
  String get planApprovalSummary => '请查看上方计划，并选择批准或继续规划';

  @override
  String get planApprovalSummaryCard => '请查看计划，并选择批准或继续规划';

  @override
  String get toolApprovalSummary => '执行工具需要批准';

  @override
  String get planApproval => '计划批准';

  @override
  String get approvalRequired => '需要批准';

  @override
  String get approvalStatusPending => '待批准';

  @override
  String get approvalStatusApproved => '已批准';

  @override
  String get approvalStatusApprovedForSession => '本次会话已批准';

  @override
  String get approvalStatusRejected => '已拒绝';

  @override
  String get approvalStatusResolved => '已解决';

  @override
  String get viewEditPlan => '查看计划';

  @override
  String get keepPlanning => '继续规划';

  @override
  String get keepPlanningHint => '需要改什么...';

  @override
  String get sendFeedbackKeepPlanning => '发送反馈并继续规划';

  @override
  String get acceptAndClear => '批准并清除';

  @override
  String get acceptPlan => '批准计划';

  @override
  String get continuePlanning => '继续规划';

  @override
  String get reject => '拒绝';

  @override
  String get approve => '批准';

  @override
  String get always => '始终';

  @override
  String get approveOnce => '仅此一次';

  @override
  String get approveForSession => '本次会话期间允许';

  @override
  String get approveAlways => '始终允许';

  @override
  String get approveAlwaysSub => '';

  @override
  String get approveSessionMain => '本次会话允许';

  @override
  String get approveSessionSub => '';

  @override
  String get permissionDefaultDescription => '标准权限提示';

  @override
  String get permissionAutoDescription => '让 Claude 通过内置安全检查自动处理审批';

  @override
  String get permissionAutoDescriptionAntigravity =>
      '让 Antigravity 自动判断哪些操作需要审批';

  @override
  String permissionAutoDescriptionProvider(String provider) {
    return '让 $provider 自动判断哪些操作需要审批';
  }

  @override
  String get antigravityModelAfterStartNote => '会话开始后可以切换模型。';

  @override
  String get antigravityUsagePlanNote =>
      '请在 Antigravity 中查看套餐剩余额度。上下文用量会显示在各会话中。';

  @override
  String get antigravityUsageRefreshHint => '点按刷新即可获取套餐剩余用量（5 小时和每周）。';

  @override
  String get antigravityUsageApiKeyNote => '使用 API 密钥时没有套餐额度。上下文用量会显示在各会话中。';

  @override
  String optionalCliTabsSubtitle(String agents) {
    return '仅当在已连接的 Mac 或 PC 上检测到相应的 CLI 时，才会显示 $agents 的标签页。';
  }

  @override
  String sessionProviderUnavailable(String provider) {
    return '当前连接的 Bridge 无法使用 $provider。';
  }

  @override
  String get permissionAcceptEditsDescription => '自动批准文件编辑';

  @override
  String get permissionPlanDescription => '仅分析和规划，不执行';

  @override
  String get permissionBypassDescription => '跳过所有权限提示';

  @override
  String get executionDefaultDescription => '标准权限提示';

  @override
  String get executionAcceptEditsDescription => '自动批准文件编辑';

  @override
  String get executionFullAccessDescription => '跳过大多数审批提示';

  @override
  String get codexPlanModeDescription => '先起草计划，再等待批准后执行';

  @override
  String get sandboxRestrictedDescription => '在受限环境中运行命令';

  @override
  String get sandboxNativeDescription => '在原生环境中运行命令';

  @override
  String get sandboxNativeCautionDescription => '在原生环境中运行命令（谨慎）';

  @override
  String get sheetSubtitleApproval => '控制哪些操作需要你的审批';

  @override
  String get sheetSubtitleSandboxCodex => 'Codex 默认启用沙箱以确保安全。禁用后将允许完全访问系统。';

  @override
  String get sheetSubtitleSandboxClaude => 'Claude 默认在原生环境运行。启用沙箱将限制系统访问。';

  @override
  String get sheetSubtitleModel => '不同模型在速度、能力和成本上各有差异。';

  @override
  String get sheetSubtitleEffort => '更高的 Effort 会进行更深入的分析，但需要更多时间和成本。';

  @override
  String get claudeEffortLowDesc => '更快响应，分析较少';

  @override
  String get claudeEffortMediumDesc => '速度与质量的平衡';

  @override
  String get claudeEffortHighDesc => '更深入的分析';

  @override
  String get claudeEffortXHighDesc => '复杂工作的扩展推理';

  @override
  String get claudeEffortMaxDesc => '最深入，最慢';

  @override
  String get claudeUltracodeDesc => '所有任务都以多代理工作流执行，令牌用量会大幅增加';

  @override
  String get claudeUltracodeOn => '开启';

  @override
  String get claudeUltracodeOff => '关闭';

  @override
  String get reasoningEffortNoneDesc => '无推理';

  @override
  String get reasoningEffortMinimalDesc => '最快，分析最少';

  @override
  String get reasoningEffortLowDesc => '更快响应，分析较少';

  @override
  String get reasoningEffortMediumDesc => '速度与质量的平衡';

  @override
  String get reasoningEffortHighDesc => '更深入的分析';

  @override
  String get reasoningEffortXhighDesc => '最深入，最慢';

  @override
  String get reasoningEffortMaxDesc => '针对最难问题的最大推理深度';

  @override
  String get reasoningEffortUltraDesc => '最大推理并自动委派任务';

  @override
  String get reasoningEffortModelSpecificDesc => '模型特定的推理级别';

  @override
  String get changePermissionModeTitle => '更改权限模式';

  @override
  String changePermissionModeBody(String mode) {
    return '切换到 $mode 会重启当前会话。你的对话会被保留。';
  }

  @override
  String get changeExecutionModeTitle => '更改执行模式';

  @override
  String changeExecutionModeBody(String mode) {
    return '切换到 $mode 会重启当前会话。你的对话会被保留。';
  }

  @override
  String get changeApprovalPolicyTitle => '更改 Approval Policy';

  @override
  String changeApprovalPolicyBody(String mode) {
    return '切换到 $mode 会重启当前会话。你的对话会被保留。';
  }

  @override
  String get codexApprovalUntrustedDescription => '仅自动运行受信任命令，其他操作都需要确认';

  @override
  String get codexApprovalOnRequestDescription => '仅在代理判断需要时请求确认';

  @override
  String get codexApprovalOnFailureDescription => '默认直接执行，仅在失败时请求额外权限（已弃用）';

  @override
  String get codexApprovalNeverDescription => '永不请求确认，失败会立即返回';

  @override
  String get codexAutoReview => '自动审查';

  @override
  String get codexAutoReviewDescription => '让 Codex 自动审查审批请求';

  @override
  String get codexAutoReviewDisabledByPolicy => '已被组织的 Browser Use 政策禁用';

  @override
  String get codexAutoReviewUnavailableDescription => '关闭审批时不可用';

  @override
  String get guardianApprovalTitle => '自动审查已批准';

  @override
  String get guardianApprovalMediumRisk => '中等风险';

  @override
  String get guardianApprovalHighRisk => '高风险';

  @override
  String get guardianApprovalDetails => '详细信息';

  @override
  String get guardianApprovalHideDetails => '收起详细信息';

  @override
  String guardianApprovalAuthorization(String authorization) {
    return '授权级别：$authorization';
  }

  @override
  String get enablePlanModeTitle => '启用 Plan Mode';

  @override
  String get disablePlanModeTitle => '关闭 Plan Mode';

  @override
  String get enablePlanModeBody => '启用 Plan Mode 会重启当前会话。你的对话会被保留。';

  @override
  String get disablePlanModeBody => '关闭 Plan Mode 会重启当前会话。你的对话会被保留。';

  @override
  String get changeSandboxModeTitle => '更改沙箱模式';

  @override
  String changeSandboxModeBody(String mode) {
    return '切换到 $mode 会重启当前会话。你的对话会被保留。';
  }

  @override
  String get messagePlaceholder => '给 Claude 发消息...';

  @override
  String get codexMessagePlaceholder => '给 Codex 发消息...';

  @override
  String get antigravityMessagePlaceholder => '给 Antigravity 发消息...';

  @override
  String providerMessagePlaceholder(String provider) {
    return '给 $provider 发消息...';
  }

  @override
  String get queuedInputForReconnect => '已加入重连队列';

  @override
  String get queuedInputPendingDelivery => '等待发送确认';

  @override
  String get queuedInputWaitingForUsageLimit => '等待用量限制解除 · 正在确认重置时间';

  @override
  String queuedInputForUsageLimit(String time) {
    return '等待用量限制解除 · 计划于 $time 发送';
  }

  @override
  String get queuedInputForNextTurn => '已排队到下一轮';

  @override
  String get sessionCardQueuedInput => '已排队';

  @override
  String queuedInputImageCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 张图片',
    );
    return '$_temp0';
  }

  @override
  String get tooltipSteerQueuedMessage => '将排队消息作为指令发送';

  @override
  String get tooltipMoveQueuedMessageToInput => '将排队消息移到输入框';

  @override
  String get tooltipCancelQueuedMessage => '取消排队消息';

  @override
  String get reconnecting => '与 Mac 或 PC 的连接暂时中断。正在自动重新连接...';

  @override
  String get reconnectingQueuedMessages =>
      '与 Mac 或 PC 的连接暂时中断。正在自动重新连接；排队消息已保留。';

  @override
  String get disconnectedMessagesQueued => '无法连接到 Mac 或 PC。操作会保存在此设备上，并在重连后发送。';

  @override
  String get sessionQueuedForReconnect => '会话已加入重连队列';

  @override
  String get resumeAlreadyQueued => '恢复已在队列中';

  @override
  String get resumeQueuedForReconnect => '恢复已加入重连队列';

  @override
  String get pendingActionWillCreateOnReconnect => '重连后将创建';

  @override
  String get pendingActionWillResumeOnReconnect => '重连后将恢复';

  @override
  String get pendingActionStatus => '等待中';

  @override
  String get pendingActionProcessingStatus => '正在恢复';

  @override
  String get pendingActionProcessingStartStatus => '准备中';

  @override
  String get pendingActionProcessingStartDescription => '正在 Mac 或 PC 上准备会话';

  @override
  String get pendingActionProcessingResumeDescription => '包含大量图片的会话可能需要更长时间';

  @override
  String get pendingActionProcessingStartTitle => '正在创建新会话';

  @override
  String get pendingActionProcessingResumeTitle => '正在加载会话历史';

  @override
  String get tooltipCancelPendingAction => '取消等待中的操作';

  @override
  String get queuedLocally => '已在本地排队';

  @override
  String get processingOnBridge => '正在 Mac / PC 上处理';

  @override
  String get offlinePendingNewSessionTitle => '新会话等待中';

  @override
  String get offlinePendingResumeTitle => '恢复等待中';

  @override
  String diffLines(int count) {
    return '$count 行 diff';
  }

  @override
  String changedLines(int count) {
    return '$count 行变更';
  }

  @override
  String hunkCount(int count) {
    return '$count 个 hunk';
  }

  @override
  String fileCount(int count) {
    return '$count 个文件';
  }

  @override
  String get tapInterruptHoldStop => '点按：中断，长按：停止';

  @override
  String get rewind => '回退';

  @override
  String get rewindToHere => '回退到这里';

  @override
  String get editMessage => '编辑消息';

  @override
  String get switchModel => '切换模型';

  @override
  String get sendingStopsRunningWork => '发送后会停止仍在运行的工作。';

  @override
  String get declinedMessageNotSent => '消息未发送，请重试。';

  @override
  String get restoreFilesToHere => '将文件恢复到此时';

  @override
  String get copyMessage => '复制消息';

  @override
  String get rewindModeConversationAndCode => '恢复对话和代码';

  @override
  String get rewindModeConversationOnly => '仅恢复对话';

  @override
  String get rewindModeCodeOnly => '仅恢复代码';

  @override
  String get rewindConfirmTitle => '确认回退';

  @override
  String rewindConfirmBody(Object mode) {
    return '模式：$mode\n\n此操作无法撤销。要继续吗？';
  }

  @override
  String get rewindCannotRewindFiles => '无法回退文件';

  @override
  String get codexRewindConfirmTitle => '回退对话？';

  @override
  String get codexRewindConfirmBody => '将聊天恢复到此消息之前，并把该消息放回输入框。文件更改会保留。';

  @override
  String get fork => '分叉';

  @override
  String get forkConversation => '分叉对话';

  @override
  String get forkConversationTitle => '分叉对话？';

  @override
  String get forkConversationBody => '从此回复创建一个新会话。当前会话不会改变。';

  @override
  String get forkTargetNotFound => '找不到可用于分叉的用户消息';

  @override
  String get tapToRetry => '点按重试';

  @override
  String diffSummaryAddedRemoved(int added, int removed) {
    return '+$added/-$removed 行';
  }

  @override
  String lineCountSummary(int count) {
    return '$count 行';
  }

  @override
  String get toolResult => '工具结果';

  @override
  String get browserActivityCompleted => '浏览器操作已完成';

  @override
  String get answered => '已回答';

  @override
  String agentIsAsking(Object agent) {
    return '$agent 正在提问';
  }

  @override
  String get submitAllAnswers => '提交全部答案';

  @override
  String submitWithCount(int count) {
    return '提交（已选择 $count 项）';
  }

  @override
  String get selectOptionsToSubmit => '请选择要提交的选项';

  @override
  String get typeYourAnswer => '输入你的回答...';

  @override
  String get orTypeCustomAnswer => '或输入自定义回答...';

  @override
  String get otherAnswer => '其他回答...';

  @override
  String get questionLabel => '问题';

  @override
  String get answerHidden => '为保护隐私已隐藏';

  @override
  String get selectAllThatApply => '选择所有适用项';

  @override
  String get noScreenshotsYet => '还没有截图';

  @override
  String get screenshotButtonHint => '使用聊天工具栏中的截图按钮来捕获截图。';

  @override
  String get screenshotsWillAppearHere => 'Claude 会话中的截图会显示在这里。';

  @override
  String allWithCount(int count) {
    return '全部 ($count)';
  }

  @override
  String get noImages => '没有图片';

  @override
  String get failedToDeleteImage => '删除图片失败';

  @override
  String get failedToDownloadImage => '下载图片失败';

  @override
  String get failedToShareImage => '分享图片失败';

  @override
  String get deleteScreenshot => '要删除截图吗？';

  @override
  String get cannotBeUndone => '此操作无法撤销。';

  @override
  String get changes => '变更';

  @override
  String get refresh => '刷新';

  @override
  String get diffCompareSideBySide => '并排';

  @override
  String get diffCompareSlider => '滑块';

  @override
  String get diffCompareOverlay => '叠加';

  @override
  String get diffCompareToggle => '切换';

  @override
  String get diffBefore => '变更前';

  @override
  String get diffAfter => '变更后';

  @override
  String get diffNewFile => '新文件';

  @override
  String get diffDeleted => '已删除';

  @override
  String get diffNoImage => '没有图片';

  @override
  String get noChanges => '没有变更';

  @override
  String get showAll => '显示全部';

  @override
  String get setupGuideTitle => '设置指南';

  @override
  String get guideAboutTitle => '把电脑上的代理，\n装进口袋。';

  @override
  String get guideAboutDescription =>
      '在手机上与运行于自己 Mac / PC 上的 Codex、Claude、Antigravity 对话、审批步骤并查看变更。';

  @override
  String get guideAboutSdkNoteTitle => '关于 Claude Agent SDK';

  @override
  String get guideAboutSdkNoteBody =>
      '它相当于 Claude Code 的库版本。可以共享历史记录以及 .claude、CLAUDE.md 等配置文件，审批流程体验也大致相同。';

  @override
  String get guideAboutDiagramTitle => '工作方式';

  @override
  String get guideAboutDiagramPhone => '当前设备';

  @override
  String get guideAboutDiagramBridge => 'Bridge 服务';

  @override
  String get guideAboutDiagramClaude => 'Codex · Claude\nAntigravity';

  @override
  String get guideAboutDiagramCaption =>
      '你的代码和配置始终留在自己的 Mac 或 PC 上，Bridge 负责连接应用与本地代理。';

  @override
  String get guideBridgeTitle => '在 Mac / PC 上\n启动 Bridge';

  @override
  String get guideBridgeDescription => '在 Mac 或 PC 的终端中启动 Bridge，即可从本应用或手机连接。';

  @override
  String get guideBridgePrerequisites => '前置条件';

  @override
  String get guideBridgePrereq1 => '已安装 Node.js 22.19+ 的 Mac / PC';

  @override
  String get guideBridgePrereq2 =>
      'Claude 需要设置 ANTHROPIC_API_KEY 或 BRIDGE_ALLOW_CLAUDE_OAUTH=1';

  @override
  String get guideBridgePrereq3 => '使用 Codex 或 Antigravity 时请先完成 CLI 登录';

  @override
  String get guideBridgeStep1 => '使用 npx 运行（推荐）';

  @override
  String get guideBridgeStep1Command => 'npx --yes sozoro-bridge@latest';

  @override
  String get guideBridgeStep2 => '或全局安装';

  @override
  String get guideBridgeStep2Command =>
      'npm install -g sozoro-bridge\nsozoro-bridge';

  @override
  String get guideBridgeQrNote => '启动后，终端中会显示二维码和连接地址';

  @override
  String get guideConnectionTitle => '连接设备';

  @override
  String get guideConnectionDescription => '启动 Bridge 后，只需扫描二维码即可立即开始使用。';

  @override
  String get guideConnectionQr => '扫描二维码';

  @override
  String get guideConnectionQrDescription =>
      '扫描 macOS 应用或终端中的二维码，会自动填入地址和 API 密钥。';

  @override
  String get guideConnectionManual => '手动输入 / SSH';

  @override
  String get guideConnectionManualDescription =>
      '可手动输入 ws://<IP 地址>:8765 与 API 密钥，也支持通过 SSH 远程启动 Bridge。';

  @override
  String get guideConnectionRecommended => '推荐';

  @override
  String get guideTailscaleTitle => '远程访问';

  @override
  String get guideTailscaleDescription =>
      '如果要在家外使用，Tailscale（VPN）可以帮助你安全地远程连接。';

  @override
  String get guideTailscaleStep1 => '在 Mac / 电脑和手机上都安装 Tailscale';

  @override
  String get guideTailscaleStep2 => '使用同一个账号登录';

  @override
  String get guideTailscaleStep3 =>
      '使用 Tailscale IP（ws://100.x.x.x:8765）或对应二维码连接';

  @override
  String get guideTailscaleWebsite => 'Tailscale 官网';

  @override
  String get guideTailscaleWebsiteHint => '访问官网获取更详细的设置说明。';

  @override
  String get guideLaunchdTitle => '自动启动设置';

  @override
  String get guideLaunchdDescription =>
      '如果每次手动启动 Bridge 太麻烦，你可以将它配置为 Mac 或 PC 开机时自动启动。';

  @override
  String get guideLaunchdCommand => '设置命令';

  @override
  String get guideLaunchdCommandValue => 'npx --yes sozoro-bridge@1 setup';

  @override
  String get guideLaunchdRecommendation => '建议先通过手动启动验证一切正常，再在稳定后注册为服务。';

  @override
  String get guideAutostartMacDescription =>
      '使用 launchd 注册。Shell 环境（nvm、Homebrew 等）会自动继承。';

  @override
  String get guideAutostartLinuxDescription =>
      '创建 systemd 用户服务。适用于 Raspberry Pi 及其他 Linux 主机。';

  @override
  String get guideReadyTitle => '全部就绪！';

  @override
  String get guideReadyDescription =>
      '在 Mac 或电脑上启动 Bridge 后，扫描二维码即可开始首个会话。如果电脑不在身边，也可以先体验演示模式。';

  @override
  String get guideReadyStart => '开始使用';

  @override
  String get guideReadyHint => '你也可以随时在设置中重新打开本指南';

  @override
  String get creatingSession => '正在创建会话...';

  @override
  String get resolvingLinkedSession => '正在查找会话...';

  @override
  String get resumingLinkedSession => '正在恢复会话...';

  @override
  String get sessionUnavailableTitle => '会话不可用';

  @override
  String get sessionUnavailableDescription =>
      '已连接的 Mac 或 PC 上没有此会话。请从最近的会话中打开。';

  @override
  String get openRecentSessions => '打开最近的会话';

  @override
  String get copyForAgent => '复制给 Agent';

  @override
  String get messageHistory => '消息历史';

  @override
  String get viewChanges => '查看变更';

  @override
  String get screenshot => '截图';

  @override
  String get debug => '调试';

  @override
  String get logs => '日志';

  @override
  String get viewApplicationLogs => '查看应用日志';

  @override
  String get mockPreview => 'Mock 预览';

  @override
  String get viewMockChatScenarios => '查看 Mock 聊天场景';

  @override
  String get promptHistory => '提示词历史';

  @override
  String get frequent => '常用';

  @override
  String get recent => '最近';

  @override
  String get searchHint => '搜索...';

  @override
  String get noMatchingPrompts => '没有匹配的提示词';

  @override
  String get noPromptHistoryYet => '还没有提示词历史';

  @override
  String get promptHistoryFilters => '筛选';

  @override
  String get promptHistoryFilterThisDevice => '在此设备使用过的历史';

  @override
  String get promptHistoryFilterThisBot => '当前 Bot';

  @override
  String get promptHistoryFilterThisProject => '当前打开的项目';

  @override
  String get promptHistoryFilterThisBridge => '已连接的 Mac / PC';

  @override
  String get promptHistoryFilterFavorites => '收藏';

  @override
  String get promptHistoryFilterCommands => '命令和技能';

  @override
  String get promptHistoryOpenProjectEmptyHint => '打开的项目筛选仅适用于新版应用记录的历史。';

  @override
  String get promptHistorySectionTitle => '提示词历史';

  @override
  String get promptHistorySyncTitle => '同步提示词历史';

  @override
  String get promptHistoryNotSyncedYet => '尚未同步';

  @override
  String promptHistoryLatestSync(String time) {
    return '上次同步：$time';
  }

  @override
  String promptHistorySyncedBridges(int count) {
    return '已同步 $count 台 Mac / PC';
  }

  @override
  String promptHistorySyncSummaryWithFailures(int synced, int failed) {
    return '已同步 $synced 个，失败 $failed 个';
  }

  @override
  String promptHistoryBridgeId(String id) {
    return 'Bridge ID: $id';
  }

  @override
  String promptHistoryOtherBridgeRegistrations(String registrations) {
    return '其他注册: $registrations';
  }

  @override
  String get promptHistoryNoSyncTime => '没有同步时间';

  @override
  String get approvalQueue => '审批队列';

  @override
  String get resetQueue => '重置队列';

  @override
  String get swipeSkip => '跳过';

  @override
  String get swipeSend => '发送';

  @override
  String get swipeDismiss => '忽略';

  @override
  String get swipeApprove => '批准';

  @override
  String get swipeReject => '拒绝';

  @override
  String get allClear => '全部处理完！';

  @override
  String itemsProcessed(int count) {
    return '已处理 $count 项';
  }

  @override
  String bestStreak(int count) {
    return '最佳连击：$count';
  }

  @override
  String get tryAgain => '再试一次';

  @override
  String get waitingForTasks => '正在等待任务';

  @override
  String get agentReadyForPrompt => 'Agent 已准备好接收你的下一个提示。';

  @override
  String get backToSessions => '返回会话列表';

  @override
  String get working => '进行中...';

  @override
  String get waitingForApprovalRequests => '正在等待 Agent 发来的审批请求。';

  @override
  String get noActiveSessions => '没有活动中的会话';

  @override
  String get startSessionToBegin => '启动一个会话后，即可开始接收审批请求。';

  @override
  String get settingsTitle => '设置';

  @override
  String get settingsCategoryConnection => '连接';

  @override
  String get settingsCategoryAppearance => '外观';

  @override
  String get settingsCategoryInput => '聊天';

  @override
  String get settingsCategoryAgents => '智能体';

  @override
  String get settingsCategoryGit => 'Git 与 Diff';

  @override
  String get settingsCategoryNotifications => '通知';

  @override
  String get settingsCategoryUsage => '用量';

  @override
  String get settingsCategoryUsageSummary => '套餐额度与已用令牌';

  @override
  String get settingsCategorySupport => '支持与分享';

  @override
  String get settingsCategorySupportSummary => '支持者、评价与分享';

  @override
  String get settingsCategoryAbout => '关于';

  @override
  String get settingsCategoryAboutSummary => '版本、更新日志与许可';

  @override
  String get settingsGroupDisplay => '显示';

  @override
  String get settingsGroupCode => '代码';

  @override
  String get settingsGroupSending => '发送消息';

  @override
  String get settingsGroupAttachments => '附件';

  @override
  String get settingsGroupPerformance => '性能';

  @override
  String get settingsGroupSessions => '会话';

  @override
  String get settingsGroupFilesAndApps => '文件与应用';

  @override
  String get settingsGroupDiffView => '差异视图';

  @override
  String get settingsEnabledAgents => '启用的智能体';

  @override
  String get settingsBridgeMachine => '已连接的 Mac / PC';

  @override
  String get settingsNotConnected => '未连接';

  @override
  String get settingsStatusOnline => '在线';

  @override
  String get settingsStatusOffline => '离线';

  @override
  String get settingsStatusChecking => '检查中';

  @override
  String get settingsStatusDisconnectedTitle => '未连接 Mac / PC';

  @override
  String get settingsStatusDisconnectedBody => '连接到 Mac 或 PC 后，此处会显示状态。';

  @override
  String get settingsSearchHint => '搜索设置';

  @override
  String get settingsSearchNoResults => '没有匹配的设置';

  @override
  String get settingsOn => '开';

  @override
  String get settingsOff => '关';

  @override
  String get sectionGeneral => '通用';

  @override
  String get sectionConnectionAccounts => '连接与账户';

  @override
  String get sectionNotifications => '通知';

  @override
  String get sectionSupport => '支持';

  @override
  String get sectionEditor => '编辑器';

  @override
  String get textDensity => '文字密度';

  @override
  String get textDensityDescription => '在系统文字大小的基础上再应用此应用倍率。100% 保持系统设置不变。';

  @override
  String get multiPaneBreakpoint => '分栏显示宽度';

  @override
  String multiPaneBreakpointDescription(int threePaneWidth) {
    return '窗口宽度不小于此值时，会话列表与对话并排显示。宽度小于 ${threePaneWidth}pt 时打开工具，会显示在列表的位置。';
  }

  @override
  String multiPaneBreakpointCurrentSplit(int width) {
    return '当前宽度 ${width}pt · 分栏显示';
  }

  @override
  String multiPaneBreakpointCurrentSingle(int width) {
    return '当前宽度 ${width}pt · 单栏显示';
  }

  @override
  String multiPaneBreakpointMatchCurrent(int width) {
    return '按当前宽度分栏（${width}pt）';
  }

  @override
  String multiPaneBreakpointReset(int width) {
    return '恢复默认（${width}pt）';
  }

  @override
  String get codeFontSize => '代码字体大小';

  @override
  String get codeFontFamily => '代码字体';

  @override
  String get codeFontPreview => '预览';

  @override
  String get indentSize => '缩进大小';

  @override
  String get indentSizeSubtitle => '列表缩进使用的空格数';

  @override
  String get gitDiffInteractionMode => 'Git diff 手势';

  @override
  String get gitDiffQuickActions => '快捷操作';

  @override
  String get gitDiffQuickActionsDescription =>
      '单指横向滑动可暂存、取消暂存或还原 hunk。长行会自动换行。';

  @override
  String get gitDiffScrollFirst => '优先横向滚动';

  @override
  String get gitDiffScrollFirstDescription =>
      '长行不换行，可按 hunk 横向滚动。Git 操作请使用长按菜单或底部按钮。';

  @override
  String get imagePasteShortcut => '图片粘贴快捷键';

  @override
  String get imagePasteShortcutCtrlV => 'Ctrl+V';

  @override
  String get imagePasteShortcutCtrlVDescription =>
      'macOS 推荐使用。保留 Cmd+V 用于普通粘贴和听写工具。';

  @override
  String get imagePasteShortcutCommandV => 'Cmd+V';

  @override
  String get imagePasteShortcutCommandVDescription =>
      '可能会与听写应用、剪贴板管理器和文本扩展工具冲突。';

  @override
  String get gitDiffFocusAutoLandscape => '在 diff 专注模式中切换为横屏';

  @override
  String get gitDiffFocusAutoLandscapeDescription =>
      '在移动布局中，进入 diff 专注模式时会锁定为横屏。退出专注模式后恢复正常旋转。';

  @override
  String get remoteGitStatusBadge => '用浅色徽标显示未同步的 Git 提交';

  @override
  String get remoteGitStatusBadgeDescription =>
      'fetch 后，如果当前分支可 push 或 pull，会在会话页 Git 按钮上显示浅色徽标。';

  @override
  String get sectionAbout => '关于';

  @override
  String get theme => '主题';

  @override
  String get themeSystem => '跟随系统';

  @override
  String get themeLight => '浅色';

  @override
  String get themeDark => '深色';

  @override
  String get logoStyleTitle => '标志';

  @override
  String get logoStyleDescription => '列表页左上角标志的显示样式。';

  @override
  String get logoStyleStandard => '标准';

  @override
  String get logoStyleThemeColor => '主题色';

  @override
  String get logoStyleMono => '单色';

  @override
  String get appIconTitle => '应用图标';

  @override
  String get appIconMonthlySupporterPerk => '这是月度 Supporter 特典。';

  @override
  String appIconSettingsSubtitle(String device) {
    return '可以更改 $device 主屏幕上显示的图标。';
  }

  @override
  String get appIconSupporterDialogTitle => '月度 Supporter 特典';

  @override
  String get appIconSupporterSectionLabel => '月度 Supporter 特典';

  @override
  String get appIconPickerTitle => '选择应用图标';

  @override
  String get appIconPickerSubtitle => '可以选择主屏幕上显示的图标。';

  @override
  String get appIconOptionDefaultTitle => '深色 · 发光';

  @override
  String get appIconOptionLightThemeTitle => '浅色 · 主题色';

  @override
  String get appIconOptionDarkThemeTitle => '深色 · 主题色';

  @override
  String get appIconOptionLightMonoTitle => '浅色 · 单色';

  @override
  String get appIconOptionDarkMonoTitle => '深色 · 单色';

  @override
  String get language => '语言';

  @override
  String get languageSystem => '跟随系统';

  @override
  String get voiceInput => '语音输入';

  @override
  String get pushNotifications => '推送通知';

  @override
  String get pushNotificationsSubtitle => '接收 Mac 或 PC 上运行的会话的通知';

  @override
  String get pushNotificationsUnavailable => '完成 Firebase 设置后可用';

  @override
  String get version => '版本';

  @override
  String get loading => '加载中...';

  @override
  String get loadingSessions => '正在加载会话列表...';

  @override
  String get setupGuideSubtitle => '第一次使用？从这里开始';

  @override
  String get openSourceLicenses => '开源许可';

  @override
  String get githubRepository => 'GitHub 仓库';

  @override
  String get changelog => '更新日志';

  @override
  String get changelogTitle => '更新日志';

  @override
  String get showAllMain => '显示全部（main）';

  @override
  String get changelogFetchError => '加载更新日志失败';

  @override
  String get fcmBridgeNotInitialized => 'Bridge 尚未初始化';

  @override
  String get fcmTokenFailed => '获取 FCM Token 失败';

  @override
  String get fcmRegistrationFailed => '注册通知失败';

  @override
  String get fcmEnabled => '通知已启用';

  @override
  String get fcmEnabledPending => '重新连接后将注册通知';

  @override
  String get fcmDisabled => '通知已禁用';

  @override
  String get fcmDisabledPending => '重新连接后将取消注册通知';

  @override
  String get pushPrivacyMode => '隐私模式';

  @override
  String get pushPrivacyModeSubtitle => '在通知中隐藏项目名称和内容';

  @override
  String get workerNotifications => '工作会话通知';

  @override
  String get workerNotificationsSubtitle =>
      '选择此设备接收哪些由 Bot 或会话启动的工作会话通知。“仅需处理”包括批准、提问、失败和目标停止。';

  @override
  String get workerNotificationsAttention => '仅需处理';

  @override
  String get workerNotificationsOff => '关闭';

  @override
  String get updateNotificationLanguage => '更新通知语言';

  @override
  String get notificationLanguageUpdated => '通知语言已更新';

  @override
  String get defaultNotRecommended => '默认（不推荐）';

  @override
  String get imageAttached => '图片已附加';

  @override
  String get usageConnectToView => '连接到 Mac 或 PC 后查看用量';

  @override
  String get usageFetchFailed => '获取失败';

  @override
  String get usageFiveHour => '5 小时';

  @override
  String get usageSevenDay => '7 天';

  @override
  String get usageMonth => '1 个月';

  @override
  String get settingsUsageSectionTitle => '用量';

  @override
  String get settingsUsageNoData => '未找到用量数据。';

  @override
  String get settingsUsageAllHidden => '所有用量项目均已隐藏。';

  @override
  String get usageVisibilityTitle => '显示的用量项目';

  @override
  String get usageVisibilityDescription => '选择在会话列表和设置页面中显示的工具与配额分组。';

  @override
  String get usageVisibilityButtonTooltip => '配置显示项目';

  @override
  String get usageSummaryItemsTitle => '会话列表的用量项目';

  @override
  String get usageSummaryItemsDescription => '选择在会话列表标题中显示的额度。工具顺序与新建会话面板一致。';

  @override
  String get usageSummaryPreviewLabel => '预览';

  @override
  String get usageSummaryItemsReset => '恢复默认';

  @override
  String get usageSummarySmartTitle => '智能显示';

  @override
  String get usageSummarySmartDescription => '每周额度用完的工具只显示 1w。';

  @override
  String get usageDisplayModeRemaining => '剩余';

  @override
  String get usageDisplayModeUsed => '已用';

  @override
  String get usageOpenSettingsHint => '打开用量详情';

  @override
  String get usagePaceOnTrack => '进度正常';

  @override
  String get usagePaceSlightlyAhead => '消耗稍快';

  @override
  String get usagePaceAhead => '消耗较快';

  @override
  String get usagePaceFarAhead => '消耗很快';

  @override
  String get usagePaceSlightlyBehind => '略有余量';

  @override
  String get usagePaceBehind => '余量充足';

  @override
  String get usagePaceFarBehind => '余量非常充足';

  @override
  String usagePaceExpected(int percent) {
    return '预计已用 $percent%';
  }

  @override
  String get usagePaceWillLast => '按当前速度预计可用到重置';

  @override
  String usagePaceRunsOutIn(String duration) {
    return '按当前速度预计约 $duration 后达到上限';
  }

  @override
  String get usagePaceAtLimit => '已达到上限';

  @override
  String usageCompactResetIn(String duration) {
    return '$duration后重置';
  }

  @override
  String usageCompactRunsOutIn(String duration) {
    return '$duration后达到上限';
  }

  @override
  String get settingsNewSessionTabs => '新建会话标签页';

  @override
  String get settingsNewSessionTabsDescription => '更改新建会话时显示的 AI 工具顺序。';

  @override
  String get showHiddenDirectories => '显示隐藏文件夹';

  @override
  String get showHiddenDirectoriesSubtitle => '在新建会话的文件夹浏览器中显示以 . 开头的文件夹。';

  @override
  String get bridgeStatusLocal => '已连接到本机';

  @override
  String get bridgeStatusLan => '通过局域网连接';

  @override
  String get bridgeStatusTailscale => '通过 Tailscale 连接';

  @override
  String get bridgeStatusSsh => '通过 SSH 连接';

  @override
  String get bridgeStatusConnected => '已连接';

  @override
  String get bridgeStatusReconnecting => '正在重新连接…';

  @override
  String get showBridgeNameInSessionList => '显示 Mac / PC 名称';

  @override
  String get showBridgeNameInSessionListSubtitle =>
      '在会话列表顶部显示当前连接的 Mac 或 PC 的名称。';

  @override
  String workerGroupCount(int count) {
    return '$count 个工作会话';
  }

  @override
  String get workerGroupExpand => '显示工作会话卡片';

  @override
  String get workerGroupCollapse => '收起工作会话卡片';

  @override
  String workerParentEnded(String name) {
    return '$name（已结束）';
  }

  @override
  String workerParentDeleted(String name) {
    return '$name（已删除）';
  }

  @override
  String get workerOpenParent => '打开启动它的会话';

  @override
  String get workerParentUnnamed => '未命名会话';

  @override
  String get hideRunningWorkers => '在运行中隐藏工作会话';

  @override
  String get hideRunningWorkersSubtitle =>
      '显示在此 Bridge 上手动启动的会话。需要审批或出现错误等需要关注的工作会话仍会显示。';

  @override
  String get noManualRunning => '没有正在运行的手动启动会话';

  @override
  String get prioritizePinnedRunningSessions => '置顶的运行中会话优先显示';

  @override
  String get prioritizePinnedRunningSessionsSubtitle =>
      '将置顶的会话以及置顶项目的会话排在运行中会话列表的最前面。关闭后，置顶不会改变排列顺序。';

  @override
  String get autoRenameSessions => '自动 Rename';

  @override
  String autoRenameSessionsSubtitle(String agents) {
    return '在首次智能体回复后自动为 $agents 会话命名';
  }

  @override
  String get showCodexPersistent => 'Persistent 模式';

  @override
  String get showCodexPersistentSubtitle =>
      '在支持的模型滑块旁显示 ∞。Codex 可持续工作数小时，可能会消耗大量额外用量。';

  @override
  String get showExtendedCodexEfforts => '在 Effort 滑块中显示 Max / Ultra';

  @override
  String get showExtendedCodexEffortsSubtitle =>
      '当所选 Codex 模型支持时，在滑块中添加 Max 和 Ultra';

  @override
  String get newSessionTabCodex => 'Codex';

  @override
  String get newSessionTabClaudeCode => 'Claude';

  @override
  String usageResetAt(String time) {
    return '重置时间：$time';
  }

  @override
  String get usageAlreadyReset => '已重置';

  @override
  String attachedImages(int count) {
    return '已附加图片 ($count)';
  }

  @override
  String get attachedImagesNoCount => '已附加图片';

  @override
  String get failedToFetchImages => '无法获取图片';

  @override
  String get responseTimedOut => '响应超时';

  @override
  String failedToFetchImagesWithError(String error) {
    return '获取图片失败：$error';
  }

  @override
  String get retry => '重试';

  @override
  String get codexWriterConflictGuidance =>
      '请关闭 Codex Desktop 或 Codex App，然后重试。';

  @override
  String resumePathNotAllowed(String path) {
    return '“$path”不在 Bridge 允许的文件夹内。请将其加入 BRIDGE_ALLOWED_DIRS（以英文逗号分隔）并重启 Bridge。';
  }

  @override
  String get clipboardNotAvailable => '无法访问剪贴板';

  @override
  String get failedToLoadImage => '加载图片失败';

  @override
  String get generatedImagePromptLabel => '提示词';

  @override
  String get generatedImageDetailsLabel => '详情';

  @override
  String get generatedImageHideDetailsLabel => '收起详情';

  @override
  String get generatedImageStatusLabel => '状态';

  @override
  String get generatedImageSavedPathLabel => '已保存文件';

  @override
  String get previousImage => '上一张图片';

  @override
  String get nextImage => '下一张图片';

  @override
  String generatedImagePositionLabel(int current, int total) {
    return '生成的图片 $current / $total';
  }

  @override
  String get noImageInClipboard => '剪贴板中没有图片';

  @override
  String get failedToReadClipboard => '读取剪贴板失败';

  @override
  String imageLimitReached(int max) {
    return '最多允许 $max 张图片';
  }

  @override
  String imageLimitTruncated(int max, int dropped) {
    return '仅附加前 $max 张图片（忽略了 $dropped 张）';
  }

  @override
  String get selectFromGallery => '从图库选择';

  @override
  String get pasteFromClipboard => '从剪贴板粘贴';

  @override
  String get pasteImage => '粘贴图片';

  @override
  String get voiceInputLanguage => '语音输入语言';

  @override
  String get hideVoiceInput => '隐藏语音输入按钮';

  @override
  String get hideVoiceInputSubtitle => '当你使用第三方语音输入键盘时很有帮助';

  @override
  String get openGalleryDirectly => '点击图片按钮直接打开图库';

  @override
  String get openGalleryDirectlySubtitle => '立即选择图片。长按可打开附件菜单';

  @override
  String get archive => '归档';

  @override
  String get archiveConfirm => '要归档此会话吗？';

  @override
  String get archiveConfirmMessage => '此会话会从列表中隐藏，但你仍然可以在 Claude Code 中访问它。';

  @override
  String get sessionArchived => '会话已归档';

  @override
  String get archiveFailed => '归档会话失败';

  @override
  String archiveFailedWithError(String error) {
    return '归档会话失败：$error';
  }

  @override
  String get noRecentSessions => '没有最近会话';

  @override
  String get noSessionsMatchFilters => '没有会话匹配当前筛选条件';

  @override
  String get adjustFiltersAndSearch => '试试修改筛选条件或搜索词';

  @override
  String get tooltipDisplayMode => '切换卡片上显示的消息';

  @override
  String get tooltipProviderFilter => '按 AI 工具筛选';

  @override
  String get tooltipProjectFilter => '按项目筛选';

  @override
  String get tooltipNamedOnly => '只显示你已命名的会话';

  @override
  String get tooltipIndent => '增加缩进';

  @override
  String get tooltipDedent => '减少缩进';

  @override
  String get tooltipSlashCommand => '输入命令或技能';

  @override
  String get tooltipMention => '提及文件或插件';

  @override
  String get tooltipDollarMention => '输入技能或应用';

  @override
  String get tooltipSkill => '输入技能';

  @override
  String get tooltipPermissionMode => '权限模式';

  @override
  String get tooltipAttachImage => '附加图片';

  @override
  String get promptHistorySearchHint => '搜索历史';

  @override
  String get promptHistoryNoSearchResults => '没有匹配的提示词';

  @override
  String get promptHistoryKeyboardHint => '↑↓ 选择 · Enter 插入 · Esc 关闭';

  @override
  String get promptHistoryUndo => '撤销';

  @override
  String get promptHistoryDeleted => '已删除提示词';

  @override
  String get promptHistoryClearFilters => '清除筛选';

  @override
  String get promptHistoryClearSearch => '清除搜索';

  @override
  String get optionPaletteKeyboardHint => '数字键直接选择 · ↑↓ 选择 · Enter 确认 · Esc 关闭';

  @override
  String get shortcutRecallPrompt => '调出之前的提示词（输入框为空时）';

  @override
  String get tooltipPromptHistory => '打开提示词历史';

  @override
  String get tooltipVoiceInput => '开始语音输入';

  @override
  String get tooltipStopRecording => '停止录音';

  @override
  String get voiceInputUnavailable => '无法使用语音输入。请在设置中允许访问麦克风和语音识别。';

  @override
  String get tooltipSendMessage => '发送消息';

  @override
  String get tooltipRemoveImage => '移除图片';

  @override
  String get tooltipClearDiff => '清除 diff 选择';

  @override
  String get showMore => '显示更多';

  @override
  String get showLess => '显示更少';

  @override
  String get approvalShowFullRequest => '显示完整内容';

  @override
  String get approvalReviewRequired => '请先显示完整内容，然后再批准。';

  @override
  String get authErrorTitle => '需要重新登录 Claude';

  @override
  String get authErrorBody => '请在已连接的 Mac 或 PC 上重新登录 Claude。';

  @override
  String get authErrorPrimaryCommandLabel => '步骤 1';

  @override
  String get authErrorSecondaryCommandLabel => '步骤 2';

  @override
  String get authErrorAlternativeLabel => 'Shell 方式';

  @override
  String get claudeOAuthOptInTitle => '订阅认证需要明确启用';

  @override
  String get claudeOAuthOptInBody =>
      'Anthropic 允许用户登录托管平台上未经修改的 Claude Code，但 Agent SDK 指南仍要求第三方产品使用 API 密钥。因此 Sozoro 默认关闭订阅认证。';

  @override
  String get claudeOAuthOptInHint =>
      '请阅读详情，在已连接的 Mac 或 PC 上完成设置并重启。若要避免不确定性，可以改用 API 密钥：';

  @override
  String get authHelpTitle => '认证故障排查';

  @override
  String get authHelpFetchError => '加载故障排查指南失败';

  @override
  String get authHelpButton => '查看步骤';

  @override
  String get authHelpLanguageJa => '日本語';

  @override
  String get authHelpLanguageEn => 'English';

  @override
  String get authHelpLanguageZhHans => '简体中文';

  @override
  String get authHelpLanguageKo => '한국어';

  @override
  String get terminalApp => '终端应用';

  @override
  String get terminalAppSubtitle => '在外部终端应用中打开项目';

  @override
  String get terminalAppNone => '未配置';

  @override
  String get terminalAppCustom => '自定义';

  @override
  String get terminalAppName => '应用名称';

  @override
  String get terminalUrlTemplate => 'URL 模板';

  @override
  String get terminalUrlTemplateHint => '变量：host、user、port、project_path';

  @override
  String get terminalSshUser => 'SSH 用户';

  @override
  String get terminalSshUserHint => '留空时使用 Mac / PC 的 SSH 用户';

  @override
  String get openInTerminal => '在终端中打开';

  @override
  String get terminalAppNotInstalled => '无法打开终端应用';

  @override
  String get terminalAppExperimental => '实验性';

  @override
  String get terminalAppExperimentalNote =>
      '此功能仍为实验性功能。预设不一定适用于所有应用或配置。欢迎在 GitHub 上贡献新的预设！';

  @override
  String get sectionSpread => '喜欢 SOZORO 吗？';

  @override
  String get spreadAppealMessage =>
      'Sozoro 的用户还不多，继续开发需要更多人支持。如果你喜欢它，给商店评分（只点星也可以）或推荐给朋友都会很有帮助。';

  @override
  String get shareApp => '分享给朋友';

  @override
  String get shareAppSubtitle => '告诉你的朋友和同事';

  @override
  String shareText(String url) {
    return 'Sozoro: Claude & Codex\n用手机控制你的编程 Agent 📱\n#Sozoro\n$url';
  }

  @override
  String get starOnGithub => '在 GitHub 点星';

  @override
  String get rateOnStore => '在 App Store 评分';

  @override
  String get rateOnStoreAndroid => '在 Google Play 评分';

  @override
  String get supporterTitle => 'Supporter';

  @override
  String get supporterMonthlyTitle => '每月支持';

  @override
  String get supporterMonthlyPlusTitle => '每月支持 Plus';

  @override
  String get supporterSnackTitle => '请吃份零食';

  @override
  String get supporterCoffeeTitle => '请喝杯饮料';

  @override
  String get supporterLunchTitle => '请吃顿午餐';

  @override
  String get supporterStatusActive => '感谢你在支持 Sozoro。';

  @override
  String get supporterStatusInactive => '应用会继续免费开放使用。你可以在这里支持持续开发。';

  @override
  String get supporterStatusLoading => '正在检查支持状态...';

  @override
  String get supportEntryInactiveTitle => '支持一下';

  @override
  String get supportEntryInactiveSubtitle => '如果你喜欢 Sozoro，愿意支持持续开发的话我会很开心。';

  @override
  String get supportEntryOneTimeTitle => '感谢支持';

  @override
  String get supportEntryOneTimeSubtitle => '谢谢你之前的支持。';

  @override
  String get supportEntryActiveTitle => '支持中';

  @override
  String supportEntryActiveSubtitle(String date) {
    return '感谢支持。你从 $date 开始支持 Sozoro。';
  }

  @override
  String get supporterMonthlyDescription => '如果你愿意持续支持，帮助这个应用继续改进，我会很开心。';

  @override
  String get supporterMonthlyPerkLabel => '包含更换应用图标特典';

  @override
  String get supporterSnackDescription => '如果你想请我吃份零食，我会很感谢这份支持。';

  @override
  String get supporterCoffeeDescription => '如果你想请我喝一杯饮料，我会很感谢这份支持。';

  @override
  String get supporterLunchDescription => '如果你想请我吃一顿午餐，我会很感谢这份支持。';

  @override
  String get supporterBuyButton => '支持';

  @override
  String get supporterActiveButton => '支持中';

  @override
  String get supporterSubscribedButton => '已订阅';

  @override
  String get supporterRestoreButton => '恢复购买';

  @override
  String get supporterRetryButton => '重试';

  @override
  String get supporterProductsUnavailable => '当前没有可用的支持选项。';

  @override
  String get supporterRestoreNoticeTitle => '关于恢复';

  @override
  String get supporterRestoreNoticeBody =>
      '恢复购买仅适用于相同的 Apple ID 或 Google 账号。iOS 与 Android 之间的支持状态不会互通。';

  @override
  String get supporterSummaryTitle => '支持概览';

  @override
  String supporterSummarySinceChip(String date) {
    return '自 $date 起支持';
  }

  @override
  String supporterSummaryStreakChip(String duration) {
    return '已持续 $duration';
  }

  @override
  String supporterSummaryOneTimeCount(int count) {
    return '单次 ×$count';
  }

  @override
  String supporterSummarySnackCount(int count) {
    return '零食 ×$count';
  }

  @override
  String supporterSummaryCoffeeCount(int count) {
    return '饮料 ×$count';
  }

  @override
  String supporterSummaryLunchCount(int count) {
    return '午餐 ×$count';
  }

  @override
  String get supporterSummaryLessThanMonth => '不足 1 个月';

  @override
  String supporterSummaryDurationMonths(int count) {
    return '$count 个月';
  }

  @override
  String get supporterSummarySinceLabel => '开始支持';

  @override
  String get supporterSummaryStreakLabel => '持续时间';

  @override
  String get supporterSummaryOngoingLabel => '支持中';

  @override
  String get supporterSummarySupportPeriodLabel => '支持期间';

  @override
  String get supporterImpactTitle => '支持能带来什么';

  @override
  String get supporterImpactBody =>
      '如果你喜欢 Sozoro，愿意支持持续开发的话我会很开心。这个应用会继续作为免费的 OSS 提供。';

  @override
  String get supporterImpactAiTitle => '开发与维护成本';

  @override
  String get supporterImpactAiBody => 'AI 使用、真机验证、测试和发布都会带来持续成本。';

  @override
  String get supporterImpactDevicesTitle => '设备与测试';

  @override
  String get supporterImpactDevicesBody => '帮助覆盖真机验证、系统适配和持续维护的成本。';

  @override
  String get supporterImpactMotivationTitle => '持续改进的动力';

  @override
  String get supporterImpactMotivationBody => '知道这个应用真的有用，会更有动力继续做新功能和改进。';

  @override
  String get supporterPackagesTitle => '选择一种支持方式';

  @override
  String get supporterSubscriptionGroupTitle => '每月支持';

  @override
  String get supporterSubscriptionGroupBody => '如果你愿意持续支持，我会很感谢。';

  @override
  String get supporterOneTimeGroupTitle => '单次支持';

  @override
  String get supporterOneTimeGroupBody => '如果你愿意请我吃顿午餐或喝杯饮料，我会很感谢这份支持。';

  @override
  String get supporterPurchaseInfoTitle => '关于购买';

  @override
  String get supporterPurchaseInfoBody =>
      '恢复购买仅适用于相同的 Apple ID 或 Google 账号。iOS 与 Android 之间的支持状态不会互通。';

  @override
  String get supporterPurchaseInfoLink => '了解更多';

  @override
  String get supporterPrivacyPolicyLink => '隐私政策';

  @override
  String get supporterTermsOfUseLink => '使用条款（Apple 标准 EULA）';

  @override
  String get supporterLearnMoreTitle => '关于购买与支持';

  @override
  String get supporterLearnMoreBody => '了解为什么 Sozoro 保持免费，以及恢复购买与隐私设计的方式。';

  @override
  String get supporterOpenLinkFailed => '无法打开说明页面。';

  @override
  String get supporterPurchaseSuccess => '感谢你支持 Sozoro！';

  @override
  String get supporterPurchaseCancelled => '已取消购买。';

  @override
  String supporterPurchaseFailed(String message) {
    return '购买失败：$message';
  }

  @override
  String get supporterRestoreSuccess => '已恢复购买记录。';

  @override
  String supporterRestoreFailed(String message) {
    return '恢复失败：$message';
  }

  @override
  String get gitDiscardAllChangesTitle => '要放弃所有更改吗？';

  @override
  String get gitDiscardVisibleUnstagedChangesMessage => '放弃当前显示的所有未暂存更改。';

  @override
  String get gitDiscardChangeTitle => '要放弃此更改吗？';

  @override
  String get gitDiscardFileUnstagedChangesMessage => '放弃此文件中的所有未暂存更改。';

  @override
  String get gitDiscardHunkUnstagedChangesMessage => '放弃此代码块中的未暂存更改。';

  @override
  String get googleSearchSelectionAction => '用 Google 搜索';

  @override
  String get copyAsMarkdownSelectionAction => '复制为 Markdown';

  @override
  String get approvalQuestionNotificationTitle => '有一个问题 - Sozoro';

  @override
  String get approvalRequiredNotificationTitle => '等待审批 - Sozoro';

  @override
  String get exitPlanModeNotificationBody => '生成的计划需要你确认';

  @override
  String get renderErrorFallback => '无法显示此内容。';

  @override
  String get localUrlTitle => '本地 URL 打开方式';

  @override
  String get localUrlOriginal => '直接打开';

  @override
  String get localUrlReplace => '替换主机后打开';

  @override
  String get localUrlAsk => '打开前选择';

  @override
  String get localUrlHost => '替换主机';

  @override
  String get localUrlDescription =>
      '适用于代理消息中使用 localhost、127.0.0.1 或 [::1] 的 HTTP/HTTPS 链接。按 Bridge 连接保存，消息原文保持不变。';

  @override
  String get localUrlHostHelp =>
      '初始值为 Bridge 连接的 IP 地址或主机名。请输入此设备可通过 Wi-Fi、Tailscale 等网络访问的主机。URL 的端口和路径保持不变。Web 服务器也必须监听该网络可访问的地址。';

  @override
  String get localUrlInvalidHost =>
      '仅输入 IP 地址或主机名，不含协议、端口或路径。IPv6 地址请用 [ ] 括起。';

  @override
  String get annotateImage => '在图片上绘制';

  @override
  String get drawSketch => '绘制草图';

  @override
  String get sketchTitle => '草图';

  @override
  String get sketchApply => '应用';

  @override
  String get sketchAttach => '附加';

  @override
  String get sketchPen => '画笔';

  @override
  String get sketchEraser => '橡皮擦';

  @override
  String get sketchText => '文字';

  @override
  String get sketchArrow => '箭头';

  @override
  String get sketchRectangle => '矩形';

  @override
  String get sketchEllipse => '圆形';

  @override
  String get sketchUndo => '撤销';

  @override
  String get sketchRedo => '重做';

  @override
  String get sketchStrokeWidth => '线条粗细';

  @override
  String get sketchColor => '颜色';

  @override
  String get sketchDiscardTitle => '放弃更改？';

  @override
  String get sketchDiscardMessage => '草图的更改将不会保存。';

  @override
  String get sketchDiscard => '放弃';

  @override
  String get sketchKeepEditing => '继续编辑';

  @override
  String get sketchExportFailed => '无法导出草图，请重试。';

  @override
  String get sketchLoadFailed => '无法打开草图，已附加的图片保持不变。';

  @override
  String get sketchTextHint => '输入文字';

  @override
  String get sketchAddText => '添加文字';

  @override
  String get sketchCancel => '取消';

  @override
  String get tooltipEditSketch => '编辑草图';

  @override
  String get tooltipAttachmentOptions => '长按打开附件菜单';

  @override
  String get sketchSelect => '选择';

  @override
  String get sketchDelete => '删除';

  @override
  String get filePreviewModelLoadFailed => '无法加载3D模型。请确认GLB包含几何体和内嵌资源。';

  @override
  String get filePreviewModelTooLarge => '3D预览支持不超过50 MB的GLB文件。';

  @override
  String get filePreviewModelGestures => '拖动旋转 · 双指缩放';

  @override
  String get filePreviewModelReset => '重置视角';

  @override
  String get filePreviewModelWarning => '部分材质或功能可能无法准确显示。';

  @override
  String get saveToPhotos => '保存到照片';

  @override
  String get savedToPhotos => '已保存到照片';

  @override
  String get saveToPhotosFailed => '无法保存到照片，可能是不支持的格式。';

  @override
  String get photosPermissionDenied => '请在设置中允许添加照片，以保存图片和视频。';

  @override
  String get saveToFile => '保存到文件';

  @override
  String get savedToFile => '已保存';

  @override
  String get saveToFileFailed => '无法保存文件。';

  @override
  String get browserTitle => '文件';

  @override
  String get browserSearch => '搜索文件名和路径';

  @override
  String get browserBack => '返回';

  @override
  String get browserParent => '上级文件夹';

  @override
  String get browserClose => '关闭';

  @override
  String get browserAddToChat => '添加到聊天';

  @override
  String get browserRecent => '最近打开的文件';

  @override
  String get browserEmpty => '此文件夹为空';

  @override
  String get browserNoResults => '没有匹配的文件或文件夹';

  @override
  String get browserRetry => '重试';

  @override
  String get browserTimeout => '请求超时。请检查连接后重试。';

  @override
  String get browserIndexLimited => '搜索范围为已加载的文件列表。打开文件夹可查看全部项目。';

  @override
  String get browserLegacy => '请更新 Bridge 以查看完整文件夹内容。当前显示已加载的列表。';

  @override
  String get browserToggleList => '显示或隐藏文件列表';

  @override
  String get browserRefresh => '刷新';

  @override
  String get browserNotAllowed => '此文件夹超出了允许浏览的范围。';

  @override
  String get browserNotFound => '此路径已不存在。';

  @override
  String get browserUnreadable => '无法读取此文件夹。';

  @override
  String get browserCopyPath => '复制路径';

  @override
  String get browserNoRecent => '打开的文件将显示在这里。';

  @override
  String get finderReveal => '在 Finder 中显示';

  @override
  String get finderRevealLocalOnly => '无法确认 Bridge 是否运行在此 Mac 上。请检查连接后重试。';

  @override
  String get finderRevealUpdateBridge => '请更新 Bridge，以在 Finder 中显示文件。';

  @override
  String get finderRevealFailed => '无法在 Finder 中显示文件。请检查文件和 Bridge 连接。';

  @override
  String get finderRevealNotAllowed => '此位置超出允许范围。请检查 Bridge 设置中的文件访问权限。';

  @override
  String get openInExternalApp => '在外部应用中打开';

  @override
  String get localFileOpenTitle => '本地文件打开方式';

  @override
  String get localFileOpenDescription =>
      '在 macOS 上连接到本地 Bridge 时，HTML、PDF 和 Office 等安全文件会使用系统默认应用打开。按住 Option 点击可反向操作。';

  @override
  String get localFileOpenModeExternal => '使用默认应用打开安全文件';

  @override
  String get localFileOpenModePreview => '始终在应用内预览';

  @override
  String get localFileOpenModeAsk => '每次询问';

  @override
  String get localFileOpenExternalHtmlWarning =>
      '在外部浏览器中打开 HTML 会执行 JavaScript。';

  @override
  String get localFileOpenUnsafeFileType => '出于安全原因，无法在外部应用中打开此文件类型。';

  @override
  String get localFileOpenUpdateBridge => '请更新 Bridge，以使用默认应用打开文件。';

  @override
  String get localFileOpenFailed => '无法打开文件。请检查文件和 Bridge 连接。';

  @override
  String get localFileOpenNotAllowed => '此位置超出允许范围。请检查 Bridge 设置中的文件访问权限。';

  @override
  String get localFileOpenLocalOnly => '无法确认 Bridge 是否运行在此 Mac 上。请检查连接后重试。';

  @override
  String get localFileOpenAskTitle => '打开文件';

  @override
  String get localFileOpenPreviewInApp => '在应用内预览';

  @override
  String get htmlPreviewLimitedNotice => '此预览已禁用脚本和外部资源。';

  @override
  String get performanceModeBridgeUpdate => '请更新Bridge以减少网络流量。当前仅在界面上隐藏详情。';

  @override
  String get liteMode => '性能模式';

  @override
  String get liteModeDescription => '减少Bridge发送的工具历史和工作过程图片。保留生成图片、附件和资源管理器图片。';

  @override
  String get chatDisplayMode => '显示模式';

  @override
  String get standardMode => '标准';

  @override
  String get followDefaultMode => '跟随设置';

  @override
  String get liteModeRunning => '运行中';

  @override
  String get liteModeWaiting => '等待批准或回答';

  @override
  String get liteModeIdle => '空闲';

  @override
  String get liteModeCompacting => '正在整理对话';

  @override
  String get liteModeStarting => '正在启动';

  @override
  String liteModeLastActivity(String elapsed) {
    return '$elapsed前收到';
  }

  @override
  String liteModeObserved(String elapsed) {
    return '监测$elapsed';
  }

  @override
  String get demoTry => '无需连接即可体验';

  @override
  String get demoTitle => '体验 Sozoro';

  @override
  String get demoExit => '退出体验';

  @override
  String get demoRestart => '重新体验';

  @override
  String get demoDisclaimer => '离线体验 · 使用示例回复，不消耗 AI 用量，也不修改文件。';

  @override
  String get demoWelcome => '试试发送请求、批准或拒绝修改，再查看差异的流程。无需电脑或账号。';

  @override
  String get demoSuggestion => '让欢迎语更亲切一些';

  @override
  String get demoInputHint => '试着输入消息';

  @override
  String get demoInputHelp => '任何消息都会启动相同的示例流程，不会发送给 AI。';

  @override
  String get demoSend => '发送示例请求';

  @override
  String get demoProposal =>
      '此示例将把 lib/welcome.dart 中的欢迎语从“Hello”改为“Hello, Pocket!”。请选择是否允许编辑。';

  @override
  String get demoApprovalTitle => '允许此次示例编辑吗？';

  @override
  String get demoApprovalDetail => '编辑 · lib/welcome.dart\n仅修改示例数据。';

  @override
  String get demoReject => '拒绝';

  @override
  String get demoApprove => '允许一次';

  @override
  String get demoCompleted => '示例编辑已完成。请在下方查看新增和删除的行。没有修改任何实际文件。';

  @override
  String get demoRejected => '已拒绝编辑，没有任何修改。工具操作由你决定。';

  @override
  String get demoDiffSummary => '示例差异 · 新增 1 行，删除 1 行';

  @override
  String get demoFinish => '连接自己的 Mac 或 PC 后，即可使用真实项目和 AI 智能体开展工作。';

  @override
  String get demoConnect => '设置我的 Mac / PC';

  @override
  String liteModeDurationSeconds(int seconds) {
    return '$seconds秒';
  }

  @override
  String liteModeDurationMinutes(int minutes, int seconds) {
    return '$minutes分$seconds秒';
  }

  @override
  String liteModeDurationHours(int hours, int minutes) {
    return '$hours小时$minutes分';
  }

  @override
  String liteModeDurationDays(int days, int hours) {
    return '$days天$hours小时';
  }

  @override
  String get mediaFeedbackComments => '素材指令';

  @override
  String get mediaFeedbackAtTime => '在此时刻评论';

  @override
  String get mediaFeedbackWhole => '整体';

  @override
  String get mediaFeedbackVideoHint => '对此视频的指令…';

  @override
  String get mediaFeedbackImageHint => '对此图片的指令…';

  @override
  String get mediaFeedbackDone => '完成';

  @override
  String get mediaFeedbackSendHint => '自动保存 · 发送聊天时附加到末尾';

  @override
  String get mediaFeedbackSendError => '无法附加素材。请检查连接和图片数量（最多5张）。指令已保存在草稿中。';

  @override
  String get mediaFeedbackSourceChanged => '评论后素材已更新。请检查内容和时间。';

  @override
  String get mediaFeedbackConfirmSource => '应用于更新后的素材';

  @override
  String diffCommentHint(String line) {
    return '对 $line 的评论…';
  }

  @override
  String get diffCommentOutdated => '已过时 — 评论的代码行已更改';

  @override
  String get newProject => 'Create a new project';

  @override
  String get existingProject => 'Start in an existing project';

  @override
  String get multiProjectStart => 'Start in a multi-project';

  @override
  String get multiProjectHint =>
      'Work with multiple projects, such as an app and its API, in one AI session. Folders and Git repositories remain separate.';

  @override
  String providerSingleFolderOnly(String provider) {
    return '在此 Bridge 上，$provider 只能在一个文件夹中工作。请更新 Bridge，或为此多项目选择其他智能体。';
  }

  @override
  String get newProjectName => 'Folder name';

  @override
  String get newProjectParent => 'Parent folder';

  @override
  String get newProjectDescription =>
      'What would you like to build? (optional)';

  @override
  String get newProjectGit => 'Track changes with Git';

  @override
  String get newProjectSettingsSource => 'Copy AI settings from';

  @override
  String get newProjectNoSource => 'None';

  @override
  String get newProjectSettingsHint =>
      'Copies instructions, shared AI settings and skills as drafts. Excludes credentials, local-only settings and history. The first message asks the AI to adapt them to this project.';

  @override
  String get newProjectCreate => '创建项目';

  @override
  String get projectSetupWorking => 'Preparing…';

  @override
  String get projectSetupCreated => 'Created';

  @override
  String get projectSetupUpdateHint =>
      'No response. Check the Bridge connection and version; older Bridges need an update. If the folder was created, open it as an existing project.';

  @override
  String get projectSetupAdaptPrompt =>
      'First inspect the AI configuration drafts in .ccpocket-bootstrap and adapt them to this new project. Remove source-specific paths, architecture and release instructions; place useful development rules and skills in their appropriate locations. Do not modify the source project. Explain executable settings such as hooks, external commands and MCP servers and obtain confirmation before enabling them. Explain the adaptations, then proceed with the requested project.';

  @override
  String get trustProject => 'Trust this project in Codex';

  @override
  String get trustProjectHint =>
      'Allows Codex to load this folder’s configuration, hooks and rules. This is separate from command execution permissions.';

  @override
  String get initializeGit => 'Initialize Git';

  @override
  String get projectSetupDone => 'Settings saved';

  @override
  String get gitNoCommits => '尚无提交';

  @override
  String get gitHistoryTitle => '历史';

  @override
  String get gitHistoryTooltip => '提交历史';

  @override
  String get gitHistoryErrorTitle => '无法加载历史';

  @override
  String get gitHistoryErrorUnsupportedBody =>
      '此 Bridge 尚不支持提交历史。请将 Bridge 更新到最新版本后重试。';

  @override
  String get gitHistoryErrorTooLargeBody => '此提交的差异过大，无法显示。';

  @override
  String get gitHistoryCopyHash => '复制哈希';

  @override
  String get sessionProject => '项目';

  @override
  String get createProjectShort => '创建';

  @override
  String get multiProjectShort => '多项目';

  @override
  String get changeProjectLocation => '更改';

  @override
  String get chooseExistingFolder => '选择现有文件夹';

  @override
  String get defaultInputDelivery => '运行中发送的消息';

  @override
  String get defaultInputDeliverySubtitle => '发送按钮的默认操作。长按发送可使用另一种方式。';

  @override
  String get skillTriggerStyle => '技能调用符号';

  @override
  String get skillTriggerStyleSubtitle =>
      '/ 和 \$ 都可以打开技能候选。发送时会自动转换为 Claude 的 / 或 Codex 的 \$。';

  @override
  String get skillTriggerStyleBoth => '两者';

  @override
  String get skillTriggerStyleSlash => '始终 /';

  @override
  String get skillTriggerStyleDollar => '始终 \$';

  @override
  String get inputDeliverySteer => '插入';

  @override
  String get inputDeliveryQueue => '排队';

  @override
  String get inputDeliverySteerDescription => '在不停止当前回合的情况下追加指令';

  @override
  String get inputDeliveryQueueDescription => '当前回合结束后发送';

  @override
  String get sendAsSteer => '插入当前回合';

  @override
  String get sendAsQueue => '排队到下一回合';

  @override
  String get backgroundTasksRunning => '正在后台运行';

  @override
  String backgroundTasksMore(int count) {
    return '另有$count项';
  }

  @override
  String sessionCardBackgroundTasks(int count) {
    return '后台 $count';
  }

  @override
  String sessionCardTerminals(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个终端运行中',
      one: '终端运行中',
    );
    return '$_temp0';
  }

  @override
  String get liteModeBackground => '后台运行中';

  @override
  String sessionCardBackgroundAgents(int count) {
    return '子代理 $count';
  }

  @override
  String get backgroundTasksStop => '停止后台任务';

  @override
  String get recentPinnedFirst => '置顶优先';

  @override
  String get recentNewestFirst => '按时间排序';

  @override
  String get recentFilterPinnedOnly => '已置顶';

  @override
  String recentFilterProjectsSummary(String name, int count) {
    return '$name +$count';
  }

  @override
  String get recentFilterPeriod => '时间';

  @override
  String get recentDateToday => '今天';

  @override
  String get recentDateYesterday => '昨天';

  @override
  String get recentDateDayBeforeYesterday => '前天';

  @override
  String get recentDateLast7Days => '最近 7 天';

  @override
  String get recentDateLast30Days => '最近 30 天';

  @override
  String get recentDateCustom => '自定义范围…';

  @override
  String get recentDateAnyTime => '全部时间';

  @override
  String get recentFilterClear => '清除';

  @override
  String get recentAdvancedSearch => '高级搜索';

  @override
  String recentAdvancedConditions(int count) {
    return '高级条件 $count';
  }

  @override
  String get recentDisplaySettings => '显示设置';

  @override
  String get recentLayout => '布局';

  @override
  String get recentLayoutList => '列表';

  @override
  String get recentLayoutGrouped => '按项目';

  @override
  String get recentCardText => '卡片显示内容';

  @override
  String get recentPinnedSection => '已置顶';

  @override
  String get recentFavoriteProjects => '收藏';

  @override
  String get recentOtherProjects => '其他项目';

  @override
  String get recentSelectFavorites => '全选收藏';

  @override
  String get recentNoFavoriteProjects => '点按 ☆ 添加收藏';

  @override
  String get recentProjectPickerTitle => '按项目筛选';

  @override
  String get recentApply => '应用';

  @override
  String get recentReset => '重置';

  @override
  String get recentKeywords => '关键词';

  @override
  String get recentKeywordsHint => '名称、提示、摘要、项目、分支';

  @override
  String get recentSearchContent => '同时搜索对话正文';

  @override
  String get recentSearchContentHint => '较慢。搜索用户与 AI 的消息';

  @override
  String get recentDateField => '比较时间';

  @override
  String get recentDateFieldModified => '最后更新';

  @override
  String get recentDateFieldCreated => '创建';

  @override
  String get recentNamedOnly => '仅已命名';

  @override
  String get recentPinnedOnly => '仅已置顶';

  @override
  String get recentAiTool => 'AI 工具';

  @override
  String get recentRequiresBridgeUpdate => '更新 Bridge 后可用';

  @override
  String recentMatchedIn(String field) {
    return '匹配：$field';
  }

  @override
  String get recentMatchName => '名称';

  @override
  String get recentMatchFirstPrompt => '首条提示';

  @override
  String get recentMatchLastPrompt => '最后提示';

  @override
  String get recentMatchSummary => '摘要';

  @override
  String get recentMatchProject => '项目';

  @override
  String get recentMatchBranch => '分支';

  @override
  String get recentMatchContent => '正文';

  @override
  String get recentFavoriteTooltip => '收藏';

  @override
  String get contextCompactionTitle => '上下文已压缩';

  @override
  String get contextCompactionManual => '手动';

  @override
  String get contextCompactionAuto => '自动';

  @override
  String contextCompactionTokens(String before, String after) {
    return '$before → $after tokens';
  }

  @override
  String get contextCompactionShowSummary => '显示摘要';

  @override
  String get contextCompactionHideSummary => '隐藏摘要';

  @override
  String get contextCompactionOpenTranscript => '查看之前的消息';

  @override
  String get contextCompactionInProgress => '正在压缩上下文…';

  @override
  String get olderHistoryTitle => '较早的消息已省略';

  @override
  String get transcriptTitle => '之前的消息';

  @override
  String get transcriptLoadOlder => '加载更早的消息';

  @override
  String get transcriptEmpty => '没有可显示的消息';

  @override
  String get transcriptLoadFailed => '无法加载消息';

  @override
  String get transcriptBridgeUpdate => '需要更新 Bridge 才能查看之前的消息。';

  @override
  String get subagentTitle => '子代理';

  @override
  String get subagentNotFound => '此子代理的对话暂不可用。';

  @override
  String get subagentBridgeUpdate => '请更新 Bridge 以查看子代理。';

  @override
  String get githubIssuesAndPrs => 'Issue / PR';

  @override
  String get githubTabIssues => 'Issue';

  @override
  String get githubTabPrs => 'PR';

  @override
  String get githubDraft => 'Draft';

  @override
  String get githubFilterHideDrafts => '隐藏 Draft';

  @override
  String get githubFilterDependabotOnly => '仅 dependabot';

  @override
  String get githubFilterLabel => '标签';

  @override
  String get githubFilterAllLabels => '全部标签';

  @override
  String get githubEmptyPrs => '没有打开的 PR';

  @override
  String get githubEmptyIssues => '没有打开的 Issue';

  @override
  String get githubEmptyFiltered => '没有符合筛选条件的项目';

  @override
  String get githubOpenOnGitHub => '在 GitHub 中打开';

  @override
  String get githubRecentComments => '最近的评论';

  @override
  String get githubNoComments => '暂无评论';

  @override
  String get githubNoDescription => '没有描述';

  @override
  String get githubSelectAll => '全选';

  @override
  String get githubStartFromIssueOrPr => '从 Issue / PR 开始';

  @override
  String get githubSelect => '选择';

  @override
  String get githubDeselect => '取消选择';

  @override
  String get githubClearSelection => '清除全部选择';

  @override
  String get githubSelectAllSkipsDrafts => 'Draft 会被跳过。点按即可单独加入。';

  @override
  String githubSelectedCount(int count) {
    return '已选择 $count 项';
  }

  @override
  String get githubErrorGhMissingTitle => '未找到 GitHub CLI';

  @override
  String get githubErrorGhMissingBody =>
      '请在已连接的 Mac 或 PC 上安装 GitHub CLI（gh），然后重试。';

  @override
  String get githubErrorUnauthenticatedTitle => 'GitHub CLI 未登录';

  @override
  String get githubErrorUnauthenticatedBody => '请在已连接的 Mac 或 PC 上执行以下命令，然后重试。';

  @override
  String get githubErrorNotGithubTitle => '不是 GitHub 仓库';

  @override
  String get githubErrorNotGithubBody => '此项目的 origin 远程仓库不是 GitHub。';

  @override
  String get githubErrorFailedTitle => '无法从 GitHub 加载';

  @override
  String get githubErrorTimeoutBody => 'Mac 或 PC 没有响应。请检查连接后重试。';

  @override
  String get githubErrorUnsupportedTitle => '需要更新 Bridge';

  @override
  String get githubErrorUnsupportedBody =>
      '此 Bridge 尚不支持 Issue / PR。请将 Bridge 更新到最新版本后重试。';

  @override
  String get githubChecksSuccess => 'CI 通过';

  @override
  String get githubChecksFailure => 'CI 失败';

  @override
  String get githubChecksPending => 'CI 运行中';

  @override
  String get githubScreenTitle => 'GitHub';

  @override
  String get githubTabActions => 'Actions';

  @override
  String get githubOpen => 'Open';

  @override
  String get githubAuthorBadge => 'Author';

  @override
  String githubCommentsCount(int count) {
    return '$count 条评论';
  }

  @override
  String githubLatestCommentsShown(int shown, int total) {
    return '显示最近 $shown 条（共 $total 条）';
  }

  @override
  String githubFilesChanged(int count) {
    return '$count 个文件';
  }

  @override
  String get githubFilterWorkflow => '工作流';

  @override
  String get githubFilterAllWorkflows => '所有工作流';

  @override
  String get githubEmptyRuns => '暂无工作流运行记录';

  @override
  String get githubAutoRefreshing => '自动刷新中';

  @override
  String get githubRunJobs => '作业';

  @override
  String get githubNoJobs => '暂无作业记录';

  @override
  String get githubRunStatusQueued => '排队中';

  @override
  String get githubRunStatusInProgress => '运行中';

  @override
  String get githubRunStatusSuccess => '成功';

  @override
  String get githubRunStatusFailure => '失败';

  @override
  String get githubRunStatusCancelled => '已取消';

  @override
  String get githubRunStatusSkipped => '已跳过';

  @override
  String get settingsEnabledModels => '显示的模型';

  @override
  String get settingsEnabledModelsDescription => '筛选模型选择器中显示的模型。全选时将显示所有可用模型。';

  @override
  String get settingsEnabledModelsAll => '全部模型';

  @override
  String get settingsEnabledModelsSelectAll => '全选';

  @override
  String get settingsEnabledModelsClearAll => '全部取消';

  @override
  String get settingsEnabledModelsAtLeastOne => '请至少选择一个模型';

  @override
  String get settingsEnabledModelsLoading => '正在加载模型列表…';

  @override
  String get settingsEnabledModelsUnavailable => '连接到 Mac 或 PC 后可加载可用模型列表';

  @override
  String get settingsModelPickerStyle => '模型选择方式';

  @override
  String get settingsModelPickerStyleSubtitle =>
      '点击模型名称时的显示方式。选择弹出菜单可在原地直接选择，无需再弹出底部弹窗。';

  @override
  String get modelPickerStyleBottomSheet => '底部弹窗';

  @override
  String get modelPickerStylePopupMenu => '弹出菜单';

  @override
  String get handoffToOtherAgent => '移交给其他 AI 工具';

  @override
  String get handoffTargetLabel => '移交给';

  @override
  String get handoffMethodLabel => '移交方式';

  @override
  String get handoffWithNote => '先写交接说明';

  @override
  String handoffWithNoteBody(String source) {
    return '$source 先总结工作内容再移交。原会话会停止。';
  }

  @override
  String get handoffKeepSource => '直接移交当前对话';

  @override
  String get handoffKeepSourceBody => '达到用量限制时也可使用。原会话会保留。';

  @override
  String get handoffSameDirectory => '新会话在同一目录继续。正在运行的回合会被中断。';

  @override
  String get handoffQueuedMessage => '等待发送的消息也会一并移交。';

  @override
  String get handoffInstructionLabel => '指示（可选）';

  @override
  String get usageLimitReached => '已达到用量限制';

  @override
  String usageLimitReachedUntil(String time) {
    return '已达到用量限制 · $time 重置';
  }

  @override
  String get handoffInstructionHint => '留空则继续当前任务';

  @override
  String get handoffConfirmAction => '移交';

  @override
  String handoffStarted(String agent) {
    return '已开始移交给 $agent';
  }

  @override
  String handoffCardFrom(String source) {
    return '从 $source 移交';
  }

  @override
  String handoffCardNoteRequest(String agent) {
    return '已请求给 $agent 的交接说明';
  }

  @override
  String sessionMessageFrom(String name) {
    return '来自 $name 的消息';
  }

  @override
  String sessionMessageNoticeFrom(String name) {
    return '来自 $name 的通知';
  }

  @override
  String sessionMessageReplyFrom(String name) {
    return '来自 $name 的回复';
  }

  @override
  String sessionMessageFailureFrom(String name) {
    return '$name 未回复';
  }

  @override
  String get sessionMessageOpenSender => '打开发送方会话';

  @override
  String get sessionMessageSenderGone => '发送方会话已结束';

  @override
  String sessionSendTo(String name) {
    return '已发送给 $name';
  }

  @override
  String get sessionSendNoReply => '无需回复';

  @override
  String get sessionListChecked => '已查看其他会话';

  @override
  String get sessionReplyPostponed => '已推迟回复';

  @override
  String sessionStartedWorker(String name) {
    return '已启动 $name';
  }

  @override
  String get sessionStartedWorkerUnnamed => '已启动工作会话';

  @override
  String sessionStoppedWorker(String name) {
    return '已停止 $name';
  }

  @override
  String get sessionWorkerGone => '此工作会话未在运行';

  @override
  String get sessionWorkerComplete => '已报告任务完成';

  @override
  String sessionReadChecked(String name) {
    return '已查看 $name 的最新消息';
  }

  @override
  String sessionInboxWaiting(int count) {
    return '来自其他会话的消息正在等待（$count 条）';
  }

  @override
  String get sessionInboxHeldByLimit => '已达到其他会话可自动开始回合的上限。在此会话中输入后即可送达';

  @override
  String get sessionInboxWaitingForIdle => '此会话空闲后送达';

  @override
  String get sessionInboxOpen => '查看等待中的消息';

  @override
  String get sessionInboxSheetTitle => '等待中的消息';

  @override
  String get sessionInboxDiscard => '丢弃';

  @override
  String get sessionInboxDiscardAll => '全部丢弃';

  @override
  String get sessionInboxSteer => '立即插入发送';

  @override
  String get sessionInboxSteerAll => '全部立即发送';

  @override
  String sessionInboxBadge(int count) {
    return '收件 $count';
  }

  @override
  String get localBridgeTitle => '这台 Mac 的 Bridge';

  @override
  String get localBridgeSettingsSubtitle => '状态、配对与设置';

  @override
  String get localBridgeStatusRunning => '运行中';

  @override
  String localBridgeStatusDetail(String version, int port) {
    return 'v$version · 端口 $port';
  }

  @override
  String localBridgeStatusCounts(int sessions, int clients) {
    return '会话 $sessions · 已连接设备 $clients';
  }

  @override
  String get localBridgeNotRunningTitle => 'Bridge 未运行';

  @override
  String localBridgeNotRunningBody(int port) {
    return '端口 $port 没有响应。请在终端运行以下命令启动。';
  }

  @override
  String get localBridgeSecretUnavailableTitle => '无法管理此 Bridge';

  @override
  String get localBridgeSecretUnavailableBody =>
      'Bridge 正在运行，但无法读取配对信息。可能由其他用户启动，或版本过旧。';

  @override
  String get localBridgeUpdateRequiredTitle => '需要更新 Bridge';

  @override
  String get localBridgeUpdateRequiredBody =>
      '此 Bridge 尚不支持从应用管理。请更新到最新版本并重新启动。';

  @override
  String get localBridgeErrorTitle => '无法获取 Bridge 信息';

  @override
  String get localBridgeRestartRequired => '部分更改将在重新启动后生效';

  @override
  String get localBridgeRestartNow => '重新启动以应用';

  @override
  String get localBridgeRestarting => '正在重新启动…';

  @override
  String get localBridgeRestartToUpdate => '重启并更新';

  @override
  String get localBridgeRestartingToUpdate => '正在重启并更新…';

  @override
  String get localBridgeRestartConfirmTitle => '要重新启动 Bridge 吗？';

  @override
  String get localBridgeRestartToUpdateConfirmTitle => '要重启 Bridge 以更新吗？';

  @override
  String localBridgeRestartToUpdateConfirmVersion(
    String current,
    String target,
  ) {
    return '将从 v$current 更新到 v$target。';
  }

  @override
  String localBridgeUpdateRestartBanner(String version) {
    return '有 v$version 可用。重启后将更新至最新版本';
  }

  @override
  String localBridgeUpdateManualRestartBanner(String version) {
    return '有 v$version 可用。手动重启后将更新至最新版本';
  }

  @override
  String get localBridgeRestartConfirmBody => '已连接的设备会自动重新连接。';

  @override
  String localBridgeRestartConfirmSessions(int count) {
    return '$count 个运行中的会话将被中断。';
  }

  @override
  String get localBridgeNotSupervised =>
      '此 Bridge 是手动启动的，应用无法重新启动它。请在运行它的终端中重新启动。';

  @override
  String get localBridgeRestartFailed => 'Bridge 未能重新启动';

  @override
  String get localBridgeActionFailed => '操作失败';

  @override
  String get localBridgeInvalidSettings => '部分设置无法保存';

  @override
  String get localBridgeChangePort => '管理其他端口的 Bridge';

  @override
  String get localBridgePairingTitle => '连接手机';

  @override
  String get localBridgePairingBody => '用手机上的 Sozoro 扫描二维码即可连接。';

  @override
  String get localBridgePairingSensitive => '二维码和链接仅包含地址。请在提示时另行输入 API 密钥。';

  @override
  String get localBridgePairingNoAddress =>
      '未找到其他设备可访问的地址。请连接 Wi-Fi 或 Tailscale。';

  @override
  String get localBridgeCopyLink => '复制连接链接';

  @override
  String get localBridgeShowQr => '显示二维码';

  @override
  String get localBridgeHideQr => '隐藏二维码';

  @override
  String get localBridgeRotateKey => '重新生成 API 密钥';

  @override
  String get localBridgeRotateKeyConfirmBody => '重新启动后，已配对的设备需要重新扫描二维码。';

  @override
  String get localBridgeRotateKeyDone => '已重新生成 API 密钥，重新启动后生效。';

  @override
  String get localBridgeAuthDisabled => '认证已关闭。任何能访问此端口的人都可以操作你的代理。';

  @override
  String get localBridgeToolsTitle => '所需工具';

  @override
  String get localBridgeToolsReady => '一切就绪';

  @override
  String get localBridgeToolsNotReady => '需要 Node.js、Git 以及至少一个代理';

  @override
  String get localBridgeToolsUnsupported => '需要更新 Bridge 才能检查工具';

  @override
  String get localBridgeToolReady => '可用';

  @override
  String get localBridgeToolNotInstalled => '未安装';

  @override
  String get localBridgeToolNeedsSetup => '需要设置';

  @override
  String get localBridgeToolInstall => '安装';

  @override
  String get localBridgeToolSetup => '设置';

  @override
  String get localBridgeToolDocs => '打开官方指南';

  @override
  String get localBridgeToolRecheck => '重新检查';

  @override
  String get localBridgeToolRunInTerminal => '请在终端运行后重新检查。';

  @override
  String get localBridgeToolRequired => '必需';

  @override
  String get localBridgeToolAgent => '代理';

  @override
  String get localBridgeToolOptional => '可选';

  @override
  String get localBridgeToolDescNode => '运行 Bridge 所需';

  @override
  String get localBridgeToolDescGit => '用于查看差异和分支操作';

  @override
  String get localBridgeToolDescClaude => '用于 Claude Code 会话';

  @override
  String get localBridgeToolDescCodex => '用于 Codex 会话';

  @override
  String get localBridgeToolDescAntigravity => '用于 Antigravity 会话';

  @override
  String get localBridgeToolDescCopilot =>
      '用于 GitHub Copilot 会话（实验性）。请运行 “copilot login” 并重启 Bridge，然后在“设置 > 智能体”中开启 Copilot';

  @override
  String get localBridgeToolDescGh => '用于显示 GitHub Issue 和 PR';

  @override
  String get localBridgeToolDescTailscale => '可在外安全连接';

  @override
  String get localBridgeGroupNetwork => '网络';

  @override
  String get localBridgeGroupAccess => '访问范围';

  @override
  String get localBridgeGroupAgents => '代理';

  @override
  String get localBridgeGroupSecurity => '安全';

  @override
  String get localBridgeSettingPort => '端口';

  @override
  String get localBridgeSettingHost => '监听地址';

  @override
  String get localBridgeSettingPublicWsUrl => '公开 URL';

  @override
  String get localBridgeSettingPublicWsUrlDesc => '二维码中使用的 ws:// 或 wss:// URL';

  @override
  String get localBridgeSettingAllowedDirs => '可打开项目的文件夹';

  @override
  String get localBridgeSettingFileAccess => '允许查看和共享所有文件';

  @override
  String get localBridgeSettingFileAccessDesc =>
      '已连接的设备可以预览和下载允许范围之外的文件。仅可在同一台 Mac 上通过 Finder 显示。';

  @override
  String get localBridgeSettingFileDownloadAllowAllPaths => '允许共享任何文件';

  @override
  String get localBridgeSettingFileDownloadAllowAllPathsDesc => '项目之外的文件也可以下载';

  @override
  String get localBridgeSettingInsecureNoAuth => '关闭认证';

  @override
  String get localBridgeSettingInsecureNoAuthDesc => '不推荐。任何能访问端口的人都可以操作';

  @override
  String get localBridgeSettingAllowClaudeOAuth => '使用 Claude 订阅登录';

  @override
  String get localBridgeSettingCodexAppServerMode => 'Codex app-server 共享';

  @override
  String get localBridgeSettingCodexSharedAppServerUrl => '共享 app-server URL';

  @override
  String get localBridgeSettingCodexAssistModel => 'Codex 辅助模型';

  @override
  String get localBridgeSettingCodexAssistReasoningEffort => 'Codex 辅助推理强度';

  @override
  String get localBridgeSettingNotifyGoalTurnCompleted => '同时通知 Goal 的中间回合';

  @override
  String get localBridgeSettingSessionMessaging => '会话间消息（实验性）';

  @override
  String get localBridgeSettingSessionMessagingDesc =>
      '让同一项目中各会话的代理互相发送消息。用 @ 提及其他项目的会话后，该会话也会加入。来自其他会话的请求可能会在你未操作的会话中开始一个回合。启用后新开始的会话可以使用。关闭需要重新启动';

  @override
  String get localBridgeSettingAntigravityApiKey => 'Antigravity API 密钥';

  @override
  String get localBridgeCodexModePrivate => '不共享';

  @override
  String get localBridgeCodexModeManaged => '由 Bridge 启动';

  @override
  String get localBridgeCodexModeExternal => '使用外部 app-server';

  @override
  String localBridgeSettingLockedByEnv(String env) {
    return '由环境变量 $env 指定';
  }

  @override
  String get localBridgeSettingNotSet => '未设置';

  @override
  String get localBridgeSettingNeedsRestart => '保存并重新启动后生效';

  @override
  String get localBridgeSettingsApplied => '已保存并生效';

  @override
  String get localBridgeSettingConfigured => '已设置';

  @override
  String get localBridgeSettingResetToDefault => '恢复默认';

  @override
  String get localBridgeAllowedDirsAll => '所有文件夹（不限制）';

  @override
  String get localBridgeAddFolder => '添加文件夹';

  @override
  String get localBridgePermissionsTitle => 'macOS 权限';

  @override
  String get localBridgePermissionsFooter =>
      '在“完全磁盘访问权限”和“屏幕录制”列表中显示为“Sozoro”。更改在重新启动 Bridge 后生效。';

  @override
  String get localBridgePermissionsDialogTitle => '检查 macOS 权限';

  @override
  String get localBridgePermissionsDialogBody =>
      'Bridge 已启动。为了让 Sozoro 在后台持续运行，并让代理顺畅访问你的项目文件夹和会话记录，请在系统设置中允许以下权限。之后也可以随时更改。';

  @override
  String get localBridgePermissionLoginItem => '后台运行';

  @override
  String get localBridgePermissionLoginItemDesc => '登录时启动 Bridge，关闭应用后仍继续运行';

  @override
  String get localBridgePermissionFullDisk => '完全磁盘访问权限';

  @override
  String get localBridgePermissionFullDiskDesc =>
      '让代理处理“文稿”“桌面”“下载”或外置磁盘中的项目时，不再在 Mac 上弹出确认对话框';

  @override
  String get localBridgePermissionScreenCapture => '屏幕录制';

  @override
  String get localBridgePermissionScreenCaptureDesc => '用于从手机截取这台 Mac 的屏幕';

  @override
  String get localBridgePermissionLocalNetwork => '本地网络';

  @override
  String get localBridgePermissionLocalNetworkDesc =>
      '代理连接同一网络中的设备（开发服务器、测试设备等）时使用';

  @override
  String get localBridgePermissionRequired => '必需';

  @override
  String get localBridgePermissionRecommended => '推荐';

  @override
  String get localBridgePermissionOptional => '可选';

  @override
  String get localBridgePermissionGranted => '已允许';

  @override
  String get localBridgePermissionMissing => '未允许';

  @override
  String get localBridgePermissionUnknown => '请在系统设置中查看状态';

  @override
  String get localBridgePermissionOpenSettings => '打开设置';

  @override
  String get localBridgePermissionsDialogLater => '稍后设置';

  @override
  String get localBridgePermissionsDialogFooter =>
      '在“完全磁盘访问权限”列表中显示为“Sozoro”。更改在重新启动 Bridge 后生效。';

  @override
  String get localBridgeOptionalPermissionsToggle => '可选权限';

  @override
  String get localBridgeOptionalPermissionsSubtitle => '屏幕录制、本地网络';

  @override
  String get localBridgeFirstRunReadyTitle => '这台 Mac 的 Bridge 已就绪';

  @override
  String get localBridgeFirstRunReadyBody =>
      '立即连接这台 Mac 开始会话，或用手机上的 Sozoro 扫描下方二维码。';

  @override
  String get localBridgeFirstRunConnectHere => '在这台 Mac 上使用';

  @override
  String get localBridgeDownloadNodeInstaller => '下载 Node.js 安装包 (.pkg)';

  @override
  String get localBridgeDownloadNodeInstallerHint =>
      '无需 Homebrew 或终端，直接使用官方 macOS 安装包即可安装 Node.js。';

  @override
  String get guideLocalBridgeStepPermissions => '允许 macOS 权限';

  @override
  String get guideLocalBridgeStepPermissionsDetail =>
      '启动后会出现提示，引导你在系统设置中开启完全磁盘访问权限等。之后可随时在 Bridge 管理页面查看。';

  @override
  String get localBridgeSettingPortDesc => '手机等设备连接的端口号（默认：8765）';

  @override
  String get localBridgeSettingHostDesc =>
      '接受连接的地址。0.0.0.0 表示所有网络，127.0.0.1 表示仅限这台 Mac（默认：0.0.0.0）';

  @override
  String get localBridgeSettingAllowedDirsDesc =>
      '只有这些文件夹内的文件夹可以作为项目打开（默认：主文件夹）';

  @override
  String get localBridgeSettingAllowClaudeOAuthDesc =>
      '使用 Claude 订阅而不是 API 密钥运行 Claude Code。请先确认服务条款方面的风险再开启';

  @override
  String get localBridgeSettingAntigravityApiKeyDesc =>
      'Antigravity 使用的 Gemini API 密钥。未设置时使用 agy 的 Google 登录';

  @override
  String get localBridgeSettingCodexAppServerModeDesc =>
      '是否与终端中的 Codex 共享 Codex app-server（实验性）';

  @override
  String get localBridgeSettingCodexSharedAppServerUrlDesc =>
      '共享 app-server 的 ws:// URL。使用外部 app-server 时必填';

  @override
  String get localBridgeSettingCodexAssistModelDesc => '用于自动生成会话名称和撰写提交信息的模型';

  @override
  String get localBridgeSettingCodexAssistReasoningEffortDesc =>
      '上述辅助功能的推理强度（默认：none）';

  @override
  String get localBridgeSettingNotifyGoalTurnCompletedDesc =>
      '即使 Codex Goal 仍在进行，也会在每个回合结束时通知';

  @override
  String get localBridgeChooseFolder => '选择文件夹…';

  @override
  String get localBridgeFolderPathLabel => '输入路径添加';

  @override
  String get localBridgeFoldersEmpty => '尚未添加文件夹';

  @override
  String get localBridgeUnsavedChanges => '有未保存的更改';

  @override
  String get localBridgeDiscard => '放弃';

  @override
  String get localBridgeSaved => '已保存';

  @override
  String get localBridgeLogsTitle => '日志';

  @override
  String get localBridgeLogsSubtitle => 'Bridge 的最近输出';

  @override
  String get localBridgeLogsEmpty => '没有日志';

  @override
  String get localBridgeConnectHere => '从此应用连接';

  @override
  String get localBridgeStart => '启动 Bridge';

  @override
  String get localBridgeStop => '停止';

  @override
  String get localBridgeStarting => '正在启动…（首次启动可能需要约 1 分钟）';

  @override
  String get localBridgeStopping => '正在停止…';

  @override
  String get localBridgeStartBody => '点击按钮即可在这台 Mac 上启动 Bridge。';

  @override
  String get localBridgeManagedNote => '关闭应用后 Bridge 仍会继续运行，并在登录时自动启动。';

  @override
  String get localBridgeManualStartHint => '也可以从终端启动。';

  @override
  String get localBridgeStopConfirmTitle => '要停止 Bridge 吗？';

  @override
  String get localBridgeStopConfirmBody => '已连接的设备将断开，并取消登录时自动启动。';

  @override
  String get localBridgeRequiresApproval =>
      '请在系统设置的“通用 > 登录项与扩展”中允许“CC Pocket Bridge”。';

  @override
  String get localBridgeNodeMissing => '未找到 Node.js。安装后会自动启动。';

  @override
  String localBridgeNodeTooOld(String version) {
    return 'Node.js $version 版本过旧。更新到 22.19 或更高版本后会自动启动。';
  }

  @override
  String localBridgePortInUse(int port) {
    return '端口 $port 正被其他程序占用。';
  }

  @override
  String get localBridgeStartFailed => '未能确认 Bridge 已启动';

  @override
  String get localBridgeInstallFailed =>
      '无法通过 npm 下载 Bridge。将自动重试，请检查网络连接。详情见 ~/.ccpocket/logs/bridge.log。';

  @override
  String get localBridgeSafeMode => '保存的设置导致无法启动，目前以默认设置运行。请检查设置后重新启动。';

  @override
  String get guideLocalBridgeTitle => '在这台 Mac 上\n运行 Bridge';

  @override
  String get guideLocalBridgeDescription =>
      'Bridge 是连接手机与这台 Mac 上代理的小型服务器。在 macOS 上可以由应用启动和管理。';

  @override
  String get guideLocalBridgeStep1 => '点击“启动 Bridge”';

  @override
  String get guideLocalBridgeStep1Detail => '关闭应用后仍会继续运行，并在登录时自动启动。';

  @override
  String get guideLocalBridgeStep2 => '检查所需工具';

  @override
  String get guideLocalBridgeStep2Detail =>
      '查看 Node.js、Git 以及 Codex、Claude Code、Antigravity 等的安装状态和可复制的安装命令。';

  @override
  String get guideLocalBridgeStep3 => '在本机连接或用手机扫码';

  @override
  String get guideLocalBridgeStep3Detail => '点击“从此应用连接”即可立即使用，或用手机扫描同一界面的二维码。';

  @override
  String get guideLocalBridgeOpen => '打开 Bridge 管理';

  @override
  String get guideBridgeMacAppNote =>
      '如果使用 Mac，安装 macOS 版 Sozoro 后可由应用启动 Bridge，无需下面的命令。';

  @override
  String bridgeAuthRequiredLocalBody(String host) {
    return '$host 的 Bridge 需要 API 密钥。可以在这台 Mac 的 Bridge 管理界面中连接此应用。';
  }

  @override
  String get localBridgeUnregister => '取消自动启动';

  @override
  String guideStepProgress(int current, int total) {
    return 'STEP $current / $total';
  }

  @override
  String get guideCopyLink => '复制链接';

  @override
  String get guideSendToMac => '发送到 Mac';

  @override
  String get guideSendToPc => '发送到电脑';

  @override
  String get guideOpenWebsite => '打开页面';

  @override
  String guideShareMacDownloadMessage(String url) {
    return 'Sozoro for macOS: $url';
  }

  @override
  String guideShareBridgeCommandMessage(String command) {
    return 'Sozoro Bridge:\n$command';
  }

  @override
  String get guideAboutDesktopTitle => '欢迎使用 Sozoro';

  @override
  String get guideAboutMacDescription =>
      '在这台 Mac 上使用 Codex、Claude 和 Antigravity，并在手机上无缝接续同一会话。';

  @override
  String get guideAboutDesktopDescription =>
      '通过本应用或手机控制运行在你自己的 Mac 或 PC 上的 Codex、Claude 和 Antigravity。';

  @override
  String get guideAboutDiagramDesktop => 'Mac 与手机';

  @override
  String get guideAboutHighlightLocal => '代码与凭证始终保留在自己的 Mac / PC 上';

  @override
  String get guideAboutHighlightMac => 'Mac 用户只需安装 macOS 应用，无需终端配置';

  @override
  String get guideAboutHighlightMacLocal => '直接在此 Mac 应用中启动并管理 Bridge';

  @override
  String get guideAboutHighlightHandoff => '在 CLI、桌面端和手机间无缝继续同一会话';

  @override
  String get guideHostSetupTitle => '准备你的 Mac 或电脑';

  @override
  String get guideHostSetupDescription =>
      '选择你的使用环境。如果你使用 Mac，安装 macOS 应用是最省心的方式。';

  @override
  String get guideHostTabMac => 'Mac（推荐）';

  @override
  String get guideHostTabCli => 'Linux / Windows / CLI';

  @override
  String get guideMacRecommendTitle => 'macOS 版 Sozoro';

  @override
  String get guideMacRecommendSubtitle =>
      '无需终端命令或守护进程配置，在 Mac 上安装应用即可一键启动 Bridge。';

  @override
  String get guideMacBenefit1 => '一键启动 Bridge，并支持登录时自动启动';

  @override
  String get guideMacBenefit2 => '自动检测 Node.js、Git 及各代理 CLI 安装状态';

  @override
  String get guideMacBenefit3 => '应用内直接显示配对二维码，扫码即连';

  @override
  String get guideMacInstallMethodDownload => '下载页面（.dmg）';

  @override
  String get guideMacInstallMethodHomebrew => '使用 Homebrew 安装';

  @override
  String get guideMacAppleSiliconNote =>
      '支持 Apple Silicon Mac（macOS 13 及以上）。若使用 Intel Mac 或偏好终端，请切换至 Linux / Windows / CLI 标签页。';

  @override
  String get guideMacAfterInstallTitle => '安装后的 3 个步骤';

  @override
  String get guideMacAfterInstallStep1 =>
      '在 Mac 上打开 Sozoro，点击“此 Mac 上的 Bridge”';

  @override
  String get guideMacAfterInstallStep2 => '点击“启动 Bridge”，按提示检查所需工具';

  @override
  String get guideMacAfterInstallStep3 => '用这部手机扫描显示的二维码';

  @override
  String get guideCliPrerequisitesNote =>
      '需要 Node.js 22.19+ 以及至少一个代理 CLI（Codex、Claude 或 Antigravity）。';

  @override
  String get guideCliRunTitle => '在终端中启动 Bridge';

  @override
  String get guideCliAutostartToggle => '可选：配置开机后台自动启动';

  @override
  String get guideCliAuthToggle => '各代理认证说明';

  @override
  String get guideCliAuthCodex => 'Codex：提前通过 codex CLI 登录（或设置 OPENAI_API_KEY）';

  @override
  String get guideCliAuthClaude =>
      'Claude：设置 ANTHROPIC_API_KEY（订阅登录需显式设置 BRIDGE_ALLOW_CLAUDE_OAUTH=1）';

  @override
  String get guideCliAuthAntigravity =>
      'Antigravity：提前通过 agy CLI 登录（或设置 Gemini API 密钥）';

  @override
  String get guideTailscaleSectionTitle => '想在外出时远程使用？（Tailscale）';

  @override
  String get guideReadyScanQr => '扫描二维码并连接';

  @override
  String get guideReadyLater => '稍后连接并返回首页';

  @override
  String get guideReadyDesktopTitle => '在手机上继续协作';

  @override
  String get guideReadyDesktopDescription =>
      '一切就绪！在 iOS 或 Android 上安装 Sozoro 并扫码配对，随时随地继续同一会话。';

  @override
  String get guideMobileAppCardTitle => 'Sozoro 手机版（iOS / Android）';

  @override
  String get guideMobileAppCardBody => '打开安装页面即可前往 App Store / Google Play 下载。';

  @override
  String get guideDesktopLocalConnectTip =>
      '连接本机 Bridge 时，请使用 ws://127.0.0.1:8765 以及启动时显示的 API 密钥。';

  @override
  String get settingsCategoryLocalBridge => '此 Mac 上的 Bridge';

  @override
  String get settingsCategoryShortcuts => '键盘快捷键';

  @override
  String get settingsCategoryShortcutsSummary => '导航、会话与视图快捷键';

  @override
  String get settingsConnectedBridgeSectionTitle => '已连接的 Mac / PC';

  @override
  String get settingsEditBridgeMachine => '编辑连接设置';

  @override
  String get settingsReconnectBridge => '重新连接';

  @override
  String get settingsCopyBridgeUrl => '复制 URL';

  @override
  String get settingsSwitchBridge => '切换 Mac / PC';

  @override
  String get settingsBridgeDiagnosticsTitle => '已连接的 Bridge 信息';

  @override
  String get settingsBridgeEndpointLabel => '端点';

  @override
  String get settingsBridgeTransportLabel => '传输方式';

  @override
  String get settingsBridgeTransportSecure => 'WSS（加密）';

  @override
  String get settingsBridgeTransportStandard => 'WS（标准）';

  @override
  String get settingsBridgeTransportSshTunnel => 'SSH 隧道';

  @override
  String get settingsBridgeProtocolLabel => '协议';

  @override
  String get settingsBridgeAllowedDirsLabel => '允许的目录';

  @override
  String get settingsBridgeAllowedDirsAll => '无限制 (*)';

  @override
  String get settingsConnectedBridgeToolsTitle => '已连接的 Mac / PC 的工具';

  @override
  String get settingsConnectedBridgeToolsError => '无法从已连接的 Mac 或 PC 获取工具状态';

  @override
  String get settingsCheckForUpdates => '检查更新…';

  @override
  String get settingsCheckingForUpdates => '正在检查更新…';

  @override
  String get settingsUpToDate => '已是最新版本';

  @override
  String get settingsUpdateCheckFailed => '检查更新失败';

  @override
  String get shortcutsDialogTitle => '键盘快捷键';

  @override
  String get shortcutsGroupApplication => '应用程序';

  @override
  String get shortcutsGroupNavigation => '导航';

  @override
  String get shortcutsGroupSession => '会话';

  @override
  String get shortcutsGroupViewPanes => '视图与面板';

  @override
  String get shortcutsGroupComposer => '输入框与编辑';

  @override
  String get shortcutOpenSettings => '打开设置';

  @override
  String get shortcutOpenLocalBridge => '此 Mac 上的 Bridge 设置';

  @override
  String get shortcutShowShortcuts => '显示键盘快捷键';

  @override
  String get shortcutNewSession => '新建会话';

  @override
  String get shortcutQuickSearch => '快速搜索 / 切换会话';

  @override
  String get shortcutSwitchSessionNumber => '切换到第 1–9 个会话';

  @override
  String get shortcutCloseActive => '关闭当前浮层、会话或窗口';

  @override
  String get shortcutRefresh => '刷新会话列表 / 历史记录';

  @override
  String get shortcutApproveTool => '批准待处理的工具调用';

  @override
  String get shortcutPermissionMode => '打开权限模式菜单';

  @override
  String get shortcutStopGeneration => '停止生成';

  @override
  String get shortcutToggleSidebar => '切换侧边栏';

  @override
  String get shortcutToggleGitPane => '切换 Git 差异面板';

  @override
  String get shortcutToggleExplorerPane => '切换文件浏览器面板';

  @override
  String get shortcutOpenExternalApp => '在外部应用中打开文件';

  @override
  String get shortcutRevealInFinder => '在 Finder 中显示文件';

  @override
  String get shortcutToggleGalleryPane => '切换图库面板';

  @override
  String get shortcutToggleTerminalPane => '切换终端面板';

  @override
  String get shortcutZoomIn => '放大文字';

  @override
  String get shortcutZoomOut => '缩小文字';

  @override
  String get shortcutZoomReset => '实际大小';

  @override
  String get shortcutSendMessage => '发送消息';

  @override
  String get shortcutInsertNewline => '插入换行';

  @override
  String get shortcutFindInBrowser => '在文件浏览器中查找';

  @override
  String get shortcutDismissOverlay => '关闭弹窗或面板';

  @override
  String get menuFile => '文件';

  @override
  String get menuView => '视图';

  @override
  String get menuSession => '会话';

  @override
  String get menuNewSession => '新建会话';

  @override
  String get menuCloseWindow => '关闭窗口';

  @override
  String get menuCloseSession => '关闭会话';

  @override
  String get menuCloseSettings => '关闭设置';

  @override
  String get menuReconnect => '重新连接 / 刷新';

  @override
  String get menuDisconnect => '断开连接';

  @override
  String get menuToggleSidebar => '切换侧边栏';

  @override
  String get menuQuickSearch => '快速搜索';

  @override
  String get menuGitDiff => 'Git 差异';

  @override
  String get menuFileExplorer => '文件浏览器';

  @override
  String get menuGallery => '图库';

  @override
  String get menuActualSize => '实际大小';

  @override
  String get menuZoomIn => '放大';

  @override
  String get menuZoomOut => '缩小';

  @override
  String get menuStopGeneration => '停止生成';

  @override
  String get menuPermissionMode => '权限模式…';

  @override
  String get menuLocalBridgeSettings => '此 Mac 上的 Bridge…';

  @override
  String get menuCheckForUpdates => '检查更新…';

  @override
  String get menuKeyboardShortcuts => '键盘快捷键';

  @override
  String get menuSetupGuide => '设置指南';

  @override
  String get menuChangelog => '更新日志';

  @override
  String get menuGitHubRepo => 'GitHub 仓库';

  @override
  String get plainText => '纯文本';

  @override
  String get resizeSidebar => '调整侧边栏宽度';

  @override
  String get resizeRightPane => '调整右侧面板宽度';

  @override
  String get displayPresetAll => '全部';

  @override
  String get displayPresetRecommended => '推荐';

  @override
  String get displayPresetCustom => '自定义';

  @override
  String displayPresetCustomSummary(int enabled, int total) {
    return '自定义 ($enabled/$total)';
  }

  @override
  String get displayPresetAllDescription => '显示所有工具调用、代码差异和执行结果。';

  @override
  String get displayPresetRecommendedDescription =>
      '保留任务、思考和子代理进度，同时减少 Bridge 发送的工具日志和过程图片。';

  @override
  String get displayPresetCustomDescription => '已自定义要接收和显示的对话项目。';

  @override
  String get displayItemsSectionTitle => '显示项目';

  @override
  String get displayItemsAlwaysVisibleNote => '消息正文、计划、审批、提问、生成的图片和错误始终显示。';

  @override
  String get displayItemTasks => '任务 / TODO';

  @override
  String get displayItemTasksSubtitle => '任务列表与进度清单';

  @override
  String get displayItemThinking => 'Thinking（思考）';

  @override
  String get displayItemThinkingSubtitle => '思考过程与流式显示';

  @override
  String get displayItemSubagents => '子代理 / Swarm';

  @override
  String get displayItemSubagentsSubtitle => '子代理启动、摘要和 Swarm 对话';

  @override
  String get displayItemCodeEdits => '代码编辑与差异';

  @override
  String get displayItemCodeEditsSubtitle => '文件创建、编辑及行内差异';

  @override
  String get displayItemOtherTools => '其他工具调用';

  @override
  String get displayItemOtherToolsSubtitle => '命令执行、文件读取、搜索、MCP 等';

  @override
  String get displayItemToolResults => '工具输出与附带图片';

  @override
  String get displayItemToolResultsSubtitle => '工具输出正文及截图等过程图片';

  @override
  String get stopSessionConfirmActive => '此会话当前正在运行。确定要停止吗？';

  @override
  String get stopSessionConfirmBackground => '此会话仍有正在运行的后台任务。确定要停止吗？';

  @override
  String get stopSessionConfirmActiveAndBackground =>
      '此会话当前正在运行，且仍有正在运行的后台任务。确定要停止吗？';

  @override
  String get stopSessionConfirmWorkers => '此会话仍有正在运行的工作会话。确定要连同工作会话一起停止吗？';

  @override
  String get stopSessionConfirmActiveAndWorkers =>
      '此会话当前正在运行，且仍有正在运行的工作会话。确定要连同工作会话一起停止吗？';

  @override
  String get stopSessionConfirmBackgroundAndWorkers =>
      '此会话仍有正在运行的后台任务和工作会话。确定要连同工作会话一起停止吗？';

  @override
  String get stopSessionConfirmActiveBackgroundAndWorkers =>
      '此会话当前正在运行，且仍有正在运行的后台任务和工作会话。确定要连同工作会话一起停止吗？';

  @override
  String get stopSessionKeepWorkers => '保留工作会话并停止';

  @override
  String get settingsCategoryGallerySummary => '已保存的图片和截图';

  @override
  String get addMachine => '添加 Mac / PC';

  @override
  String get openMacDownloadPage => '打开 Mac 下载页面';

  @override
  String get onboardingWelcomeTitle => '欢迎使用 Sozoro';

  @override
  String get onboardingWelcomeSubtitle =>
      '在手机上随时操控运行在 Mac 或 PC 上的 Codex、Claude 和 Antigravity。';

  @override
  String get onboardingMacRecommendedBadge => '推荐使用 Mac 版';

  @override
  String get onboardingSetupHostTitle => '准备你的 Mac / PC';

  @override
  String get onboardingSetupHostSubtitle =>
      '第一次使用？在 Mac 上安装应用即可（无需终端），Linux / Windows 可通过 CLI 启动。';

  @override
  String get onboardingOpenSetupGuide => '查看设置指南';

  @override
  String get onboardingAlreadyReadyLabel => 'Mac / PC 已经准备好了吗？';

  @override
  String get onboardingAddMachineManually => '手动添加（IP / SSH）';

  @override
  String get onboardingMacWelcomeSubtitle =>
      '在这台 Mac 上启动 Bridge，即可在本地或手机上操控 Codex、Claude 和 Antigravity。';

  @override
  String get onboardingMacHeroTitle => '在这台 Mac 上快速开始';

  @override
  String get onboardingMacHeroSubtitle => '一键启动内置 Bridge，并显示用于配对手机的二维码。';

  @override
  String get clipboardConnectButton => '从已复制的链接连接';

  @override
  String get clipboardConnectEmpty =>
      '剪贴板为空。请先在 Mac 版 Sozoro（或 Bridge 终端）中复制配对链接，然后再试。';

  @override
  String get clipboardConnectInvalid =>
      '剪贴板中未找到 Sozoro 连接链接。请从 Mac 版 Sozoro 复制配对链接（ccpocket://connect?...）或 Bridge 连接地址。';

  @override
  String bridgePairingTitle(String host) {
    return '连接到 $host';
  }

  @override
  String get bridgePairingConnecting => '正在安全连接…';

  @override
  String get bridgePairingCodeBody => '请在要连接的 Mac 或 PC 上输入此代码：';

  @override
  String get bridgePairingCodeApp => 'Mac 版 Sozoro：设置中的“这台 Mac 的 Bridge”';

  @override
  String get bridgePairingCodeTerminal => '或在终端中：';

  @override
  String get bridgePairingWaiting => '正在等待输入代码…';

  @override
  String get bridgePairingTicketUsed => '此二维码已过期或已被使用。您可以改用代码连接。';

  @override
  String get bridgePairingUnreachable =>
      '无法连接到此 Mac 或 PC。请确认两台设备位于同一网络或 Tailscale 中。';

  @override
  String get bridgePairingExpired => '代码在输入前已过期。';

  @override
  String get bridgePairingRejected => '该请求已在 Mac 或 PC 上被拒绝。';

  @override
  String get bridgePairingBusy => '请求过多，请一分钟后重试。';

  @override
  String get bridgePairingUntrusted => '无法验证连接。此网络上的通信可能被篡改。请勿在此输入 API 密钥。';

  @override
  String get bridgePairingWithCode => '使用代码连接';

  @override
  String get bridgePairingEnterKey => '输入 API 密钥';

  @override
  String get localBridgePairingOneTime => '请使用 Sozoro 应用内的扫描器。仅限一台设备，10 分钟内有效。';

  @override
  String get localBridgePairingUsed => '已有设备使用此二维码连接。';

  @override
  String get localBridgePairingNewQr => '显示新的二维码';

  @override
  String get localBridgePairingUseLinkQr => '适用于相机应用或旧版本的二维码';

  @override
  String get localBridgePairingUseOneTimeQr => '适用于应用内扫描器的二维码';

  @override
  String get localBridgePairingLinkHint =>
      '此二维码和链接仅包含地址。请在此输入手机上显示的 6 位代码。旧版本需要输入 API 密钥。';

  @override
  String get localBridgePairingRequestTitle => '有设备请求连接';

  @override
  String get localBridgePairingRequestBody => '如果这是您的设备，请输入其显示的 6 位代码。';

  @override
  String get localBridgePairingCodeLabel => '6 位代码';

  @override
  String get localBridgePairingApprove => '允许';

  @override
  String get localBridgePairingReject => '拒绝';

  @override
  String get localBridgePairingMismatch => '没有等待中的设备显示此代码。请确认后重试。';

  @override
  String localBridgePairingApproved(String name) {
    return '已允许 $name 连接。';
  }

  @override
  String get guideMacHomebrewToggle => '使用 Homebrew 安装';

  @override
  String get guideClipboardHint => '在 Mac 上复制配对链接后，可通过通用剪贴板一键连接。';

  @override
  String get guideManualConnectToggle => '手动输入或 SSH 连接';

  @override
  String get guideOpenDocs => '打开官方文档';

  @override
  String get guideOpenDocsSubtitle => '安装指南、代理配置、远程访问与故障排查';

  @override
  String get serverUnreachableMacStepTitle => '使用 macOS 版 Sozoro？';

  @override
  String get serverUnreachableMacStepBody =>
      '在 Mac 应用中打开“此 Mac 上的 Bridge”，确认 Bridge 正在运行。';

  @override
  String get openTroubleshootingDocs => '故障排查';

  @override
  String get fileEditorDiscardTitle => '放弃更改？';

  @override
  String get fileEditorDiscardBody => '对此文件的编辑尚未保存。';

  @override
  String get fileEditorDiscard => '放弃';

  @override
  String get fileEditorConflictTitle => '文件已被更改';

  @override
  String get fileEditorConflictBody => '打开后此文件已被更改。可以重新加载并放弃你的编辑，或用你的编辑覆盖它。';

  @override
  String get fileEditorReload => '重新加载';

  @override
  String get fileEditorOverwrite => '覆盖';

  @override
  String get fileEditorSaveFailed => '无法保存文件';

  @override
  String get fileEditorErrorTitle => '无法编辑此文件';

  @override
  String get fileEditorErrorUnsupportedBody =>
      '此 Bridge 尚不支持编辑文件。请将 Bridge 更新到最新版本后重试。';

  @override
  String get fileEditorErrorNotAllowedBody => '此 Bridge 不允许编辑此文件。';

  @override
  String get fileEditorErrorTooLargeBody => '超过 1 MB 的文件无法在此编辑。';

  @override
  String get fileEditorErrorNotTextBody => '只能编辑 UTF-8 文本文件。';

  @override
  String get fileEditorErrorReadOnlyBody => '此文件在已连接的 Mac 或 PC 上是只读的。';

  @override
  String get aiSettingsFilesTitle => 'AI 设置文件';

  @override
  String get aiSettingsFilesSubtitle => '编辑 Claude Code 和 Codex 的全局设置与技能';

  @override
  String get aiSettingsFilesHostNote => '这些文件位于已连接的 Mac 或 PC 上。';

  @override
  String get aiSettingsFilesEmpty => '未找到设置文件。';

  @override
  String get aiSettingsFilesTruncated => '部分文件未列出。';

  @override
  String get aiSettingsFilesErrorTitle => '无法加载设置文件';

  @override
  String get aiSettingsFilesUnsupportedBody =>
      '此 Bridge 尚不支持编辑 AI 设置。请将 Bridge 更新到最新版本后重试。';

  @override
  String get aiSettingsFilesDisconnectedBody => '请连接 Mac 或 PC 以编辑 AI 设置。';

  @override
  String get quickConnectTitle => '连接到 Mac / PC';

  @override
  String get quickConnectDescription => '输入要连接的 Mac 或 PC 的连接链接、URL 或地址。';

  @override
  String get quickConnectFieldLabel => '连接链接或地址';

  @override
  String get quickConnectPaste => '粘贴';

  @override
  String get quickConnectLinkWithKey => '包含 API 密钥的链接';

  @override
  String get quickConnectClear => '清除输入';

  @override
  String get quickConnectInvalid => '无法识别连接目标。请输入连接链接、URL 或“主机:端口”。';

  @override
  String quickConnectUnreachable(String target) {
    return '无法连接到 $target。请确认 Bridge 已启动且地址正确。';
  }

  @override
  String get quickConnectKeyRequired => '此 Mac 或 PC 需要 API 密钥。请输入密钥后重新连接。';

  @override
  String get quickConnectLinkHint =>
      '链接会在 Bridge 启动时显示在终端中。在 Mac 版 Sozoro 中可通过“复制连接链接”获取。';

  @override
  String get quickConnectAdvanced => '设置 SSH 启动等详细选项';

  @override
  String get quickConnectChecking => '正在检查…';

  @override
  String get terminalTitle => '终端';

  @override
  String get terminalNewTab => '新建终端';

  @override
  String get terminalCloseTab => '关闭终端';

  @override
  String get terminalRestart => '重新启动';

  @override
  String get terminalClear => '清屏';

  @override
  String get terminalPaste => '粘贴';

  @override
  String get terminalHideKeyboard => '隐藏键盘';

  @override
  String get terminalCopyCommand => '复制命令';

  @override
  String get terminalCommandCopied => '已复制命令';

  @override
  String get terminalErrorUnsupportedTitle => '需要更新 Bridge';

  @override
  String get terminalErrorUnsupportedBody =>
      '此 Bridge 尚不支持远程终端。请将 Bridge 更新到最新版本后重新连接。';

  @override
  String get terminalErrorDisabledTitle => '终端已禁用';

  @override
  String get terminalErrorDisabledBody =>
      '此 Bridge 已禁用远程终端（BRIDGE_DISABLE_TERMINAL=1）。请移除该标志并重启 Bridge。';

  @override
  String get terminalErrorUnavailableTitle => '此 Bridge 无法使用终端';

  @override
  String get terminalErrorUnavailableBody =>
      '无法在 Bridge 主机上加载 PTY 后端。请在主机上运行 doctor 检查安装情况。';

  @override
  String get terminalErrorNotAllowedTitle => '目录未获允许';

  @override
  String get terminalErrorNotAllowedBody =>
      '目标目录不在 BRIDGE_ALLOWED_DIRS 范围内或不存在。';

  @override
  String get terminalErrorLimitTitle => '已达到终端数量上限';

  @override
  String get terminalErrorLimitBody => '请先关闭现有终端，再打开新终端。';

  @override
  String get terminalErrorDisconnectedTitle => '已与 Bridge 断开连接';

  @override
  String get terminalErrorDisconnectedBody => '请重新连接 Bridge 以恢复终端。';

  @override
  String get terminalErrorFailedTitle => '无法启动终端';

  @override
  String get terminalToggleTooltip => '切换终端显示';

  @override
  String get terminalEmptyHint => '在 Bridge 主机上打开 Shell';

  @override
  String get frostedGlassEffect => '毛玻璃效果';

  @override
  String get frostedGlassEffectDescription =>
      '为聊天悬浮栏添加背景模糊效果。在 Android 上开启可能会增加 GPU 负载和电量消耗。';

  @override
  String get forkSession => '分叉会话';

  @override
  String get forkSessionTitle => '分叉会话？';

  @override
  String get forkSessionBody => '从当前对话的末尾创建一个新会话。当前会话不会改变。';

  @override
  String get autoReviewEscalated => '自动审查';

  @override
  String autoReviewEscalatedWithMode(String mode) {
    return '自动审查 ($mode)';
  }

  @override
  String get autoReviewEscalatedFallback => '已升级为手动批准';

  @override
  String get autoReviewTriggerDefaultFallback => '此模式下需要手动批准';

  @override
  String get autoReviewTriggerOutsideWorkspace => '访问工作区以外的资源';

  @override
  String get autoReviewTriggerHighRisk => '被标记为存在潜在风险的操作';

  @override
  String autoReviewTriggerRule(String rule) {
    return '匹配规则：$rule';
  }

  @override
  String get attachMediaFile => '附加 PDF、音频或视频';

  @override
  String mediaAttachmentLimitReached(int max) {
    return '最多可附加 $max 个媒体文件';
  }

  @override
  String mediaAttachmentTooLarge(int maxMb) {
    return '单个文件不能超过 $maxMb MB';
  }

  @override
  String get mediaAttachmentUnsupported => '仅支持附加 PDF、音频和视频文件';

  @override
  String get attachFile => '附加文件';

  @override
  String fileAttachmentLimitReached(int max) {
    return '最多可附加 $max 个文件';
  }

  @override
  String get fileAttachmentNeedsConnection => '发送附件需要连接到 Bridge';

  @override
  String get fileAttachmentStorageFull => 'Bridge 的附件存储空间已满。旧附件会在 30 天后删除';

  @override
  String get fileAttachmentExpired => '已过期';

  @override
  String get antigravityPermissionsTitle => 'Antigravity 权限规则';

  @override
  String get antigravityPermissionsSubtitle => '从审批记录管理共享的允许、询问与拒绝规则';

  @override
  String get antigravityPermissionsMenuAction => '权限规则';

  @override
  String get antigravityPermissionsManageHint => '管理 Auto 模式的永久规则';

  @override
  String get antigravityPermissionsTabHistory => '审批记录';

  @override
  String get antigravityPermissionsTabRules => '已保存规则';

  @override
  String get antigravityPermissionsConfigNote =>
      '保存到 ~/.gemini/config/config.json，并会立即生效于运行中的会话。';

  @override
  String get antigravityPermissionsThisSession => '当前会话';

  @override
  String get antigravityPermissionsAllSessions => '所有会话';

  @override
  String get antigravityPermissionsEmptyHistory =>
      '暂无审批记录。当 Antigravity 请求审批时会显示在这里。';

  @override
  String get antigravityPermissionsEmptyRules => '此列表中暂无规则。';

  @override
  String get antigravityPermissionsAddAllow => '允许';

  @override
  String get antigravityPermissionsAlreadyAllowed => '已允许';

  @override
  String antigravityPermissionsCount(int count) {
    return '$count次';
  }

  @override
  String get antigravityPermissionsEditAndAdd => '调整并添加';

  @override
  String get antigravityPermissionsDismiss => '隐藏';

  @override
  String get antigravityPermissionsClearHistory => '清空记录';

  @override
  String get antigravityPermissionsClearHistoryConfirm =>
      '确定清空所有审批记录吗？config.json 中已保存的规则不会被修改。';

  @override
  String get antigravityPermissionsAddRuleTitle => '添加权限规则';

  @override
  String get antigravityPermissionsRuleLabel => '规则';

  @override
  String get antigravityPermissionsRuleHint =>
      '例如: command(git push), mcp(server/*), read_url(example.com)';

  @override
  String get antigravityPermissionsTargetList => '目标列表';

  @override
  String get antigravityPermissionsListAllow => '允许';

  @override
  String get antigravityPermissionsListAsk => '询问';

  @override
  String get antigravityPermissionsListDeny => '拒绝';

  @override
  String get antigravityPermissionsCandidatesLabel => '推荐规则';

  @override
  String get antigravityPermissionsAddButton => '添加';

  @override
  String get antigravityPermissionsRemoveButton => '删除';

  @override
  String antigravityPermissionsBlockedByAsk(String rule) {
    return 'Ask 规则优先：$rule';
  }

  @override
  String antigravityPermissionsBlockedByDeny(String rule) {
    return 'Deny 规则优先：$rule';
  }

  @override
  String antigravityPermissionsRuleAdded(String rule) {
    return '已添加 $rule';
  }

  @override
  String get antigravityPermissionsUnsupportedBody =>
      '请更新 Bridge 以在应用中管理 Antigravity 权限规则。';

  @override
  String get antigravityPermissionsErrorTitle => '无法加载 Antigravity 权限规则';

  @override
  String get panoramaShow360 => '以 360° 全景查看';

  @override
  String get panoramaShowFlat => '以普通图片查看';

  @override
  String get settingsCategoryBot => 'Bot 与工作会话';

  @override
  String get settingsCategoryBotSummary => '显示、排序与工作会话默认设置';

  @override
  String get botThisDevice => '此设备';

  @override
  String get botAllBots => '所有 Bot';

  @override
  String get botOtherDevices => '更改也会应用到连接同一 Bridge 的其他设备。';

  @override
  String get botShowForSettings => '选择故事栏或底部标签栏后，即可调整 Bot 顺序并编辑工作会话默认设置。';

  @override
  String get botReorderMin => '有两个或更多 Bot 时即可调整顺序。';

  @override
  String get botWorkerDefaults => '工作会话默认设置';

  @override
  String get botWorkerDefaultsSummary => '权限、模型和推理强度';

  @override
  String get botWorkerDefaultsHint =>
      'Bot 或会话启动工作会话时，以及 Bot 恢复工作会话时使用这些设置。各 Bot 的单独设置优先，正在运行的会话不受影响。';

  @override
  String get botWorkerDefaultsAutoCloseHint =>
      '工作会话报告完成 1 分钟后会自动关闭，仅限可恢复的会话。各 Bot 的单独设置优先。正在讨论或等待回复的会话会保留。';

  @override
  String get botWorkerInheritHint =>
      '选择“共享”后将使用“设置 → Bot 与工作会话”中的值。未设置的项目沿用原有默认值。';

  @override
  String get botWorkerUsesShared => '工作会话使用共享设置';

  @override
  String get botWorkerEffort => '推理强度';

  @override
  String get botWorkerOverrides => '已单独设置工作会话';

  @override
  String get botWorkerFullAccessTitle => '将完全访问权限设为默认值？';

  @override
  String get botWorkerFullAccessConfirm =>
      '此更改会影响由会话启动的工作会话，以及所有未单独设置此提供方权限的 Bot。新建或恢复的工作会话无需确认即可执行命令和编辑文件。';

  @override
  String botWorkerInherited(String value) {
    return '共享 · $value';
  }

  @override
  String botWorkerInactiveEffort(String value) {
    return '无法确认此模型支持“$value”。已保留该设置，工作会话将使用当前显示的值。';
  }

  @override
  String get botWorkerModelUnavailable => '此提供方不支持所选模型。请选择其他模型或默认值。';

  @override
  String get workerPolicyGlobal => '全局工作会话策略';

  @override
  String get workerPolicyThisBot => '此 Bot 的工作会话策略';

  @override
  String workerPolicyOfBot(String name) {
    return '$name 的工作会话策略';
  }

  @override
  String get workerPolicySummary => '查看和编辑对话中保存的偏好、禁用的工具和主动程度';

  @override
  String get workerPolicyHint => '对话中提议的更改仅在你批准后保存。';

  @override
  String get workerLaunchReview => '在其他项目中启动工作器？';

  @override
  String get workerLaunchOnce => '仅允许一次';

  @override
  String get workerLaunchAlways => '始终允许此方向';

  @override
  String get workerLaunchGrants => '跨项目启动权限';

  @override
  String get workerPolicyReview => '保存工作器策略更改？';

  @override
  String get workerFrom => '来源项目';

  @override
  String get workerTo => '目标项目';

  @override
  String get workerNoGrants => '没有已保存的权限';

  @override
  String get workerLaunchWarning => '工作器可以编辑文件和执行命令。保存的权限也适用于今后从此项目到目标项目的其他任务。';

  @override
  String get workerPolicyBlockedTools => '工作会话不使用的工具';

  @override
  String get workerPolicyBlockedToolsHint => '无法使用所选工具启动工作会话。';

  @override
  String get workerPolicyAutonomy => '启动工作会话的主动程度';

  @override
  String get workerPolicyAutonomyProactive => '主动启动';

  @override
  String get workerPolicyAutonomyOnRequest => '仅在要求时';

  @override
  String get workerPolicyRules => '自然语言规则';

  @override
  String get workerPolicyNoRules => '还没有规则。聊天中提议的规则将在批准后添加。';

  @override
  String get workerPolicyAddRule => '添加规则';

  @override
  String get workerPolicyEditRule => '编辑规则';

  @override
  String get workerPolicyRuleExample =>
      '例如：Codex 平时用 Light，需要精雕细琢时用 Persistent';

  @override
  String get botDisplay => 'Bot 显示方式';

  @override
  String get botBridge => '启用 Bot';

  @override
  String get botBridgeDetail => '允许所负责项目的咨询、委派和定时任务。显示方式按设备设置。';

  @override
  String get botHidden => '隐藏';

  @override
  String get botStories => '故事栏';

  @override
  String get botTabs => '底部标签栏';

  @override
  String get botFirst => '将 Bots 放在左侧';

  @override
  String get botPaneHint => '多窗格布局使用故事栏。';

  @override
  String get botHiddenHint => '在此设备隐藏入口和报告通知。定时任务和工作会话的审批通知继续运行。';

  @override
  String get botHiddenNotice => '已隐藏 Bot。可在“设置 → Bot 与工作会话”中重新显示。';

  @override
  String get botMentionSession => '提及会话';

  @override
  String get botMentionFile => '提及文件';

  @override
  String get botNoMentions => '没有可提及的会话。此处会显示所负责项目中运行的会话。';

  @override
  String get botNotEnabled => '请在连接的 Bridge 上启用 Bot。';

  @override
  String get botSessions => '会话';

  @override
  String get botAll => '全部';

  @override
  String get botReorder => '调整 Bot 顺序';

  @override
  String get botCreate => '创建 Bot';

  @override
  String get botEdit => '编辑 Bot';

  @override
  String get botIntro => '选择项目后即可了解进度并委派工作。';

  @override
  String get botName => '名称';

  @override
  String get botProvider => '提供方';

  @override
  String get botModelDeferred => '更改将在下次请求或通话时生效。';

  @override
  String get botEffortUnavailable => '此模型不支持所选的推理强度。请选择其他强度或使用默认值。';

  @override
  String get botEffortUpdate => '请更新 Bridge 以选择推理强度。';

  @override
  String get botModelsFailed => '无法加载模型列表。';

  @override
  String get botDefault => '默认';

  @override
  String get botRole => '角色';

  @override
  String get botFirstTask => '你想先让我做什么？\n我会记住我的职责、你的偏好和从负责的项目中学到的知识。';

  @override
  String get botMemory => '记忆';

  @override
  String get botRemembered => '已更新记忆';

  @override
  String get botAssistant => 'Sozoro 指南与操作';

  @override
  String get botAutoCloseWorkers => '自动关闭已完成的工作会话';

  @override
  String get botAutoCloseWorkersHint =>
      '此 Bot 的工作会话在报告完成 1 分钟后会自动关闭，仅限可恢复的会话。正在讨论或等待回复的会话会保留。';

  @override
  String get botAdvancedSettings => '高级设置';

  @override
  String get botPermissions => 'Bot 权限';

  @override
  String get botPermissionsHint => '适用于 Bot 对话和定时任务。摘要和语音通话仍保持只读。';

  @override
  String get botWorkerSettings => '工作会话设置';

  @override
  String get botWorkerSettingsHint => '按提供方应用于新启动或恢复的工作会话。正在运行的工作会话不受影响。';

  @override
  String get botWorkerPermissions => '权限';

  @override
  String get botFullAccessWarning => '完全访问权限会在不经确认的情况下执行命令和编辑文件。';

  @override
  String get botAssistantHint => '了解使用方法，更改此设备上的主题和 Bot 显示方式。明确的设置请求会立即生效。';

  @override
  String get botShareOnce => '临时共享以便管理';

  @override
  String get botAssignProjects => '分配项目';

  @override
  String get botUnassignedHelp => '可以询问 Sozoro 的使用方法。如需了解进度或委派工作，请先分配项目。';

  @override
  String get botHelpExample => 'Sozoro 能做什么？';

  @override
  String get botWorkExample => '总结一下所负责项目的近期工作';

  @override
  String get botExploreExample => '请在不修改文件的情况下介绍一下项目';

  @override
  String get botShareOnceHint => '仅供本条消息创建或编辑多项目时使用。如需委派工作，请为 Bot 分配项目。';

  @override
  String get botProjectFolder => '文件夹';

  @override
  String get botProjectMulti => '多项目';

  @override
  String get botUnassignedHint => '输入消息…';

  @override
  String get botProjectImpact =>
      'Bot 访问范围将改变。通话和对话将结束，待确认的提议将失效，相关记忆可能被清除，以下计划将暂停。';

  @override
  String get botProjectUnassigned => '创建后不会自动分配给 Bot。';

  @override
  String get botProjects => '负责的项目';

  @override
  String get botNoProjects => '未分配项目。请先分配项目，再查看会话或委派工作。';

  @override
  String get botSearchProjects => '按名称或路径搜索';

  @override
  String get botNoProjectMatches => '没有匹配的项目';

  @override
  String get botProjectHint => '在“管理”→“创建多项目”中添加一个或多个文件夹，然后返回此处选择项目。';

  @override
  String get botForgetProject => '移除项目也会删除该项目的记忆。';

  @override
  String get botScopeChange => '变更项目将结束当前咨询和通话，并使用新对话。历史记录会保留。';

  @override
  String get botIcon => '更改图标';

  @override
  String get botHostPet => 'Bridge 上的 Codex Pets';

  @override
  String get botPetFile => '选择 Pets 精灵表';

  @override
  String get botWorkerImageFailed => '无法确认图片是否已发送给工作会话。请检查图片支持和会话状态。';

  @override
  String get botPhoto => '选择静态图片';

  @override
  String get botPetHint => '透明 PNG 或 WebP，1536 × 1872 或 1536 × 2288，最大 6 MB';

  @override
  String get botNoPet => '此 Bridge 上没有 Pets。';

  @override
  String get botInvalidIcon => '请检查图片格式、尺寸和透明度。';

  @override
  String get botReady => '待命';

  @override
  String get botBusy => '工作中';

  @override
  String get botWaiting => '待确认';

  @override
  String get botError => '出错';

  @override
  String get botUnread => '未读报告';

  @override
  String get botUnreadShort => '未读';

  @override
  String get sessionOrigin => '会话类型';

  @override
  String get sessionManualOnly => '仅手动';

  @override
  String get sessionWorkersOnly => '仅工作会话';

  @override
  String get botWorkerHistory => '此 Bot 的历史记录';

  @override
  String get botWorkers => '工作会话';

  @override
  String get botRemoved => '已删除的 Bot';

  @override
  String get botOrigin => '打开原始请求';

  @override
  String get botAsk => '询问进度或委派工作…';

  @override
  String get botReset => '重置对话';

  @override
  String get botResetHint => '清除聊天和待执行的提议。保留角色、记忆、既有请求和定时任务。';

  @override
  String get botDelete => '删除 Bot';

  @override
  String get botDeleteHint =>
      '停止此 Bot、通话和定时任务，并从 Bridge 删除对话、记忆和图标。保留工作会话和 worktree。';

  @override
  String get botPending => '待处理请求';

  @override
  String get botSource => '来源';

  @override
  String get botLastChecked => '最后查看';

  @override
  String get botStopped => '该会话已停止。';

  @override
  String get botRequest => '委派工作';

  @override
  String get botFollowUp => '继续委派';

  @override
  String get botNewWorker => '启动工作会话';

  @override
  String get botToSession => '已有会话';

  @override
  String get botSend => '请求回复';

  @override
  String get botQueue => '下一轮请求';

  @override
  String get botSupplement => '立即补充（不自动回复）';

  @override
  String get botSupplementHint => '发送到当前轮次。原请求仍会等待回复。';

  @override
  String get botStopWorker => '停止工作会话';

  @override
  String get botDestination => '目标';

  @override
  String get botWorktree => '使用独立 worktree';

  @override
  String get botPrompt => '请求内容';

  @override
  String get botApprove => '确认请求';

  @override
  String get botViewOriginal => '查看原文';

  @override
  String get botViewRequest => '查看请求';

  @override
  String get botViewReport => '查看报告';

  @override
  String get botOpenWorker => '打开工作会话';

  @override
  String get botApproval => '待审批';

  @override
  String get botStarting => '正在启动';

  @override
  String get botQueued => '排队中';

  @override
  String get botSent => '等待回复';

  @override
  String get botRequestNotSent => '上一条请求仍在等待回复，本次请求未发送。请在收到回复后重新发送。';

  @override
  String get botDeferred => '回复已延后';

  @override
  String get botReply => '已收到回复';

  @override
  String get botDelivered => '已发送，无自动回复';

  @override
  String get botDone => '已执行';

  @override
  String get botCancelled => '已取消';

  @override
  String get botExpired => '已过期';

  @override
  String get botRequestUnknown => '请求结果未知';

  @override
  String get botRequestFailed => '请求失败';

  @override
  String get botMarkResolved => '标为已解决';

  @override
  String get botResolved => '已解决';

  @override
  String get botMarkReviewed => '标为已确认';

  @override
  String get botUnknown => '需要确认';

  @override
  String get botFailed => '失败';

  @override
  String get botNoTargets => '没有可请求的会话。';

  @override
  String get botCall => '通话';

  @override
  String get botCallTargets => '要讨论的会话';

  @override
  String get botCallChoose => '选择通话的 Codex Bot';

  @override
  String get botNoCaller => '需要负责所有选中会话的 Codex Bot。';

  @override
  String get botConnected => '通话中';

  @override
  String get botConnecting => '正在连接…';

  @override
  String get botMute => '静音';

  @override
  String get botUnmute => '取消静音';

  @override
  String get botHangup => '结束通话';

  @override
  String get botRemoveHint => '移除后将停止新的共享。已共享内容将保留在通话中。';

  @override
  String get botMicError => '麦克风不可用，请检查设备权限。';

  @override
  String get botCallError => '无法连接通话，可继续聊天。';

  @override
  String get botVoice => '通话记录';

  @override
  String get botWatches => '定时任务';

  @override
  String get botNewWatch => '新建定时任务';

  @override
  String get botEditWatch => '编辑定时任务';

  @override
  String get botWatchHint => '按计划自动运行已批准的脚本或提示词，并在需要时汇报。';

  @override
  String get botWatchApprove => '批准此定时任务';

  @override
  String get botWatchCheck => '检查内容';

  @override
  String get botWatchAt => '首次运行';

  @override
  String get botWatchNext => '下次';

  @override
  String get botWatchLast => '上次';

  @override
  String get botWatchInterval => '间隔（分钟）';

  @override
  String get botWatchFloor => '可用空间低于此值时通知（GiB）';

  @override
  String get botWatchMode => '报告时机';

  @override
  String get botWatchActive => '已启用';

  @override
  String get botWatchPaused => '已暂停';

  @override
  String get botWatchPause => '暂停';

  @override
  String get botWatchResume => '恢复';

  @override
  String get botWatchRemove => '删除定时任务';

  @override
  String get botWatchChange => '输出有变化时';

  @override
  String get botWatchOnce => '仅一次';

  @override
  String get botWatchCondition => '满足条件时';

  @override
  String get botWatchMissed => '未执行';

  @override
  String get botWatchRebook => '重新安排';

  @override
  String get botWatchPending => '待报告';

  @override
  String get botWatchOutput => '发送给 Bot 的输出';

  @override
  String get botWatchIssues => '未关闭的 Issue';

  @override
  String get botWatchPulls => '未关闭的 PR';

  @override
  String get botWatchChecks => 'CI 运行状态';

  @override
  String get botWatchDisk => '可用磁盘空间';

  @override
  String get botWatchTrees => '工作树';

  @override
  String get botWatchVersion => 'Codex 版本';

  @override
  String get botWatchHasItems => '存在未关闭的项目';

  @override
  String get botWatchHasFailure => '有失败的运行';

  @override
  String get botWatchHasTrees => '有多个工作树';

  @override
  String get botWatchInvalid => '请检查一年内的未来时间、5 至 43,200 分钟的间隔和条件。';

  @override
  String get botWatchFailed => '检查失败，请检查 Bridge 上的命令和登录状态。';

  @override
  String get botDisconnected => '请重新连接 Bridge。';

  @override
  String get botUpdate => '请更新 Bridge 以使用此操作。';

  @override
  String get botConflict => '其他设备已更改，请检查最新内容。';

  @override
  String get botNotAllowed => '分配或目标已变更，请查看当前状态。';

  @override
  String get botLimit => '工作会话数量已达上限，请查看进行中的请求。';

  @override
  String get botInputError => '请检查输入及其长度。';

  @override
  String get botBusyError => '处理中，请稍后重试。';

  @override
  String get botRefused => '未能发送补充说明，没有启动新一轮。';

  @override
  String get botInterruptedShort => '已中断';

  @override
  String get botInterruptedByDisable => 'Bot 已停用，处理已中断';

  @override
  String get botInterruptionHint => '再次发送请求前，请先查看对话和工作进度。';

  @override
  String get botInterrupted => '已中断。';

  @override
  String get botTimeout => '没有响应。重试前请查看请求状态。';

  @override
  String get botUnavailable => '无法完成操作，请检查连接和目标状态。';

  @override
  String get botTooMany => '请选择较少的会话后重试。';

  @override
  String get botWorktreeError => '无法创建工作树，请检查允许的目录。';

  @override
  String get botAutoUnavailable => '无法使用 Auto。请检查提供商账号和权限设置。';

  @override
  String get botClaudeUnavailable =>
      '此 Bridge 无法运行 Claude。请检查 Bridge 上的 Claude 设置和认证。';

  @override
  String get botProviderReviewRequired => '提供商要求手动审核，因此未执行此操作。';

  @override
  String get botModelError => 'Bot 未回复，请检查提供方、登录、模型及用量限制。';

  @override
  String get botLatest => '回到最新消息';

  @override
  String get botSupplementTitle => '补充';

  @override
  String get botWorkLocation => '工作目录';

  @override
  String get botOpenApproval => '打开审批页面';

  @override
  String get botResumeWorker => '恢复工作会话';

  @override
  String get botAutoExecuted => '自动';

  @override
  String get botReconnected => '已重连';

  @override
  String get botInterruptedByRestart => '因 Bridge 重启而中断';

  @override
  String get botResumeAction => '恢复';

  @override
  String get botResumeFailed => '无法恢复原对话。可基于已保存的上下文继续。';

  @override
  String get botAlreadyCompleted => '此请求已完成。';

  @override
  String get botSetDestination => '设为目标';

  @override
  String get botInstructionHint => '输入给工作会话的指令…';

  @override
  String get botShowFullPrompt => '展开全文';

  @override
  String get botCollapsePrompt => '收起';

  @override
  String get botPersona => '人设';

  @override
  String get botPersonaHint => '可自由填写语气、称呼与性格\n例：亲切礼貌，先说结论，回复简洁';

  @override
  String get botPersonaUpdated => '已更新人设';

  @override
  String get botScheduleMode => '定时任务';

  @override
  String get botScheduleNew => '新建定时任务';

  @override
  String get botScheduleCreateAction => '创建新定时任务';

  @override
  String get botScheduleEditPrefix => '编辑';

  @override
  String get botScheduleCreateHint => '用对话描述要创建的定时任务…（例：工作日早上9点检查未处理PR）';

  @override
  String get botScheduleEditHint => '描述要如何修改此定时任务…（例：加上周五，仅在有输出时汇报）';

  @override
  String get botSchedulePickerEmpty => '暂无现有定时任务';

  @override
  String get botSchedulePickerExisting => '通过对话修改现有定时任务';

  @override
  String get botScheduleTiming => '执行时间';

  @override
  String get botScheduleOnce => '仅一次';

  @override
  String get botScheduleWeekly => '每周';

  @override
  String get botScheduleMonthly => '每月';

  @override
  String get botScheduleInterval => '固定间隔';

  @override
  String get botScheduleEveryDay => '每天';

  @override
  String get botScheduleWeekdays => '工作日';

  @override
  String get botScheduleWeekends => '周末';

  @override
  String get botScheduleAddTime => '添加时间';

  @override
  String get botScheduleMonthEnd => '月末';

  @override
  String botScheduleDayOfMonth(int day) {
    return '$day日';
  }

  @override
  String botScheduleEveryMinutes(int minutes) {
    return '每 $minutes 分钟';
  }

  @override
  String botScheduleEveryHours(int hours) {
    return '每 $hours 小时';
  }

  @override
  String get botScheduleUnitMinutes => '分钟';

  @override
  String get botScheduleUnitHours => '小时';

  @override
  String get botScheduleDateTime => '执行日期与时间';

  @override
  String get botScheduleTimeZone => '时区';

  @override
  String get botWeekdaySun => '日';

  @override
  String get botWeekdayMon => '一';

  @override
  String get botWeekdayTue => '二';

  @override
  String get botWeekdayWed => '三';

  @override
  String get botWeekdayThu => '四';

  @override
  String get botWeekdayFri => '五';

  @override
  String get botWeekdaySat => '六';

  @override
  String get botScheduleProjectNone => '不指定';

  @override
  String get botScheduleRunType => '执行内容';

  @override
  String get botScheduleScript => '脚本';

  @override
  String get botSchedulePromptOnly => '提示词';

  @override
  String get botScheduleRuntime => '运行时';

  @override
  String get botScheduleTrigger => '汇报条件';

  @override
  String get botScheduleTriggerAlways => '每次汇报';

  @override
  String get botScheduleTriggerOnChange => '有变化时';

  @override
  String get botScheduleTriggerOnOutput => '有输出时';

  @override
  String get botScheduleTriggerOnAlert => '告警（恢复前仅报一次）';

  @override
  String get botSchedulePromptLabel => '给 Bot 的提示词';

  @override
  String get botScheduleScriptLabel => '脚本';

  @override
  String get botScheduleTestRun => '测试运行';

  @override
  String get botScheduleTestRunNow => '立即测试运行';

  @override
  String get botScheduleTesting => '测试运行中…';

  @override
  String get botScheduleTestPassed => '成功';

  @override
  String get botScheduleTestFailed => '失败';

  @override
  String botScheduleExitCode(int code) {
    return '退出码 $code';
  }

  @override
  String get botScheduleNoOutput => '无输出';

  @override
  String get botScheduleTruncated => '部分输出已截断';

  @override
  String get botScheduleSendErrorToBot => '发送错误给 Bot 修复';

  @override
  String get botScheduleAskBotToRevise => '让 Bot 修改';

  @override
  String get botScheduleCreateInChat => '在对话中创建定时任务';

  @override
  String botScheduleConsecutiveFailures(int count) {
    return '连续失败 $count 次';
  }

  @override
  String get botScheduleEmpty => '暂无定时任务。在对话中告诉 Bot（如“工作日早上9点检查PR”）即可创建。';

  @override
  String get botScheduleShowScript => '显示脚本';

  @override
  String get botScheduleHideScript => '隐藏脚本';

  @override
  String get botScheduleLimit => '已达到定时任务数量上限，请先删除不需要的定时任务。';

  @override
  String get botScriptTampered => '脚本完整性校验失败，已中止执行。请重新保存该定时任务。';

  @override
  String botSchedulePausedReasonPathMissing(String paths) {
    return '因找不到文件夹而暂停：$paths';
  }

  @override
  String botSchedulePausedReasonPathMissingProject(
    String project,
    String paths,
  ) {
    return '因找不到项目「$project」的文件夹而暂停：$paths';
  }

  @override
  String botSchedulePausedReasonPathNotAllowed(String paths) {
    return '因文件夹超出允许范围而暂停：$paths';
  }

  @override
  String botSchedulePausedReasonPathNotAllowedProject(
    String project,
    String paths,
  ) {
    return '因项目「$project」的文件夹超出允许范围而暂停：$paths';
  }

  @override
  String get botSchedulePausedReasonProjectRemoved => '因目标项目已删除而暂停。';

  @override
  String get botSchedulePausedReasonProjectUnassigned => '因目标已取消分配而暂停。';

  @override
  String botSchedulePausedReasonProjectUnassignedNamed(String project) {
    return '因项目「$project」已取消分配而暂停。';
  }

  @override
  String get botSchedulePausedReasonRootsChanged => '因目标项目的文件夹配置已变更而暂停。';

  @override
  String botSchedulePausedReasonRootsChangedNamed(String project) {
    return '因项目「$project」的文件夹配置已变更而暂停。';
  }

  @override
  String botScheduleAutoPausedSingle(String name) {
    return '已自动暂停定时任务「$name」。';
  }

  @override
  String botScheduleAutoPausedMany(int count) {
    return '已自动暂停 $count 个定时任务。';
  }

  @override
  String get botViewSchedules => '查看定时任务';

  @override
  String get collapseApproval => '收起';

  @override
  String get expandApproval => '展开';

  @override
  String get fileMentionIndexTruncated => '仅显示部分文件列表。请在 Explore 中浏览全部文件。';

  @override
  String get hideProjectFromHistory => '在历史中隐藏此项目';

  @override
  String hiddenProjectAdded(String name) {
    return '已在历史中隐藏 $name';
  }

  @override
  String get hiddenProjects => '隐藏的项目';

  @override
  String get hiddenProjectsDescription =>
      '这些项目的会话不会显示在历史中，适用于连接到此 Bridge 的所有设备。';

  @override
  String get showHiddenProjects => '同时显示隐藏的项目';

  @override
  String get showingHiddenProjects => '正在显示隐藏项';

  @override
  String get hiddenProjectsTempDirs => '临时文件夹';

  @override
  String get hiddenProjectsTempDirsSubtitle => '/tmp 和 Bridge 所在机器的临时文件夹';

  @override
  String get hiddenProjectsPatternHint => '路径或模式（例如 ~/Workspace/*-e2e）';

  @override
  String get hiddenProjectsPatternHelp =>
      '* 匹配文件夹名的一部分，** 匹配其下所有内容。不含 / 的模式只与文件夹名比较。';

  @override
  String get hiddenProjectsEmpty => '尚未添加路径或模式';

  @override
  String get usageDetailsTitle => '此对话的用量';

  @override
  String get usageDetailsContext => '上下文';

  @override
  String get usageDetailsCost => '费用';

  @override
  String get tokenUsageTitle => '通过 Sozoro 使用的令牌';

  @override
  String get tokenUsageToday => '今天';

  @override
  String get tokenUsageThisWeek => '本周';

  @override
  String get tokenUsageThisMonth => '本月';

  @override
  String tokenUsageTokens(String count) {
    return '$count 令牌';
  }

  @override
  String tokenUsageCached(String percent) {
    return '其中缓存读取 $percent';
  }

  @override
  String get tokenUsageEmpty => '从现在开始记录，下一轮对话起将显示在这里。';

  @override
  String get tokenUsageNote => '金额按 API 标准价格估算，并非实际收费。仅统计通过此 Bridge 的用量。';

  @override
  String get tokenUsageUnpriced => '价格未知的模型用量未计入金额。';

  @override
  String get tokenUsageUnknownModel => '未记录模型';

  @override
  String get usageDetailsEstimatedCost => '估算费用';

  @override
  String get usageDetailsEstimatedNote =>
      '按 API 标准价格换算的估算值，并非实际收费。可能不包含子代理的用量。';

  @override
  String get usageDetailsReportedNote => '由工具计算的估算金额，可能与实际账单不同。';

  @override
  String get usageDetailsPartialNote => '未包含部分轮次，例如恢复会话之前的轮次。';

  @override
  String get usageDetailsCreditsNote =>
      '按 1 credit = 0.01 USD 换算。套餐内包含的额度不会额外收费。';

  @override
  String get usageDetailsDuration => '用时';

  @override
  String get usageDetailsInput => '输入 token';

  @override
  String usageDetailsCached(String count) {
    return '其中缓存 $count';
  }

  @override
  String get usageDetailsOutput => '输出 token';

  @override
  String usageDetailsThought(String count) {
    return '其中思考 $count';
  }

  @override
  String get usageDetailsToolCalls => '工具调用';

  @override
  String get usageDetailsFileEdits => '文件编辑';

  @override
  String get usageDetailsLoadedNote => '用时及以下各项仅统计已加载的历史记录。';

  @override
  String get claudeTrustTitle => '信任此项目的 Claude 设置吗？';

  @override
  String get claudeTrustChangedTitle => '此项目的 Claude 设置已更改';

  @override
  String get claudeTrustBody =>
      '信任后，下面的 hooks 和 MCP 服务器会在会话启动等时机于 Bridge 电脑上自动运行。请勿信任来源不明的项目。';

  @override
  String get claudeTrustChangedBody =>
      '自你信任以来，hooks、MCP 服务器或其他设置有新增或更改。请检查标为“新”的项目。';

  @override
  String get claudeTrustInstructionsOnlyBody =>
      '没有会自动运行的 hooks 或 MCP 服务器。信任后将加载 CLAUDE.md、技能等指令。';

  @override
  String get claudeTrustRestrictedHint => '不信任也可以开始。此时不会加载项目的设置、CLAUDE.md 和技能。';

  @override
  String get claudeTrustScriptsHint => '这些设置更改后会再次询问。不会检测其调用的脚本内容的更改。';

  @override
  String claudeTrustWorktreeOf(String path) {
    return '信任对象：$path 及其 worktree';
  }

  @override
  String get claudeTrustNew => '新';

  @override
  String get claudeTrustFileContent => '文件内容';

  @override
  String get claudeTrustFileUnreadable => '文件过大、无法读取或链接到项目之外，因此无法显示。';

  @override
  String get claudeTrustFileWithheld => '该文件位于 Bridge 允许的文件夹之外，因此只显示名称。';

  @override
  String get claudeTrustCannotTrust => '有设置无法显示，因此不能从应用中信任。';

  @override
  String claudeTrustOther(String names) {
    return '同时加载：$names';
  }

  @override
  String get claudeTrustAndStart => '信任并开始';

  @override
  String get claudeTrustStartRestricted => '受限启动';

  @override
  String get claudeTrustAndReload => '信任并加载';

  @override
  String get claudeTrustContentChanged => '设置在你检查期间发生了更改。请重新检查。';

  @override
  String get claudeTrustNoResponse => 'Bridge 没有响应。请检查连接。';

  @override
  String get claudeTrustConnectionChanged => '连接已切换，因此未记录信任。请关闭后重试。';

  @override
  String get claudeTrustReloaded => '已加载项目设置';

  @override
  String get claudeTrustNextStart => '已信任。下次启动此会话时加载设置';

  @override
  String get claudeTrustAlready => '已信任。设置会在会话启动时加载';

  @override
  String get claudeTrustNoticeTitle => '已受限启动';

  @override
  String get claudeTrustNoticeBody =>
      '此项目的 Claude 设置（hooks、MCP、CLAUDE.md 等）尚未确认信任，因此未加载。';

  @override
  String get claudeTrustReview => '检查设置';
}
