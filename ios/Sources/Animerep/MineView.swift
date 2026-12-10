import SwiftUI

struct MineView: View {
    @StateObject private var api = APIClient.shared
    @StateObject private var downloads = DownloadStore.shared
    @State private var showLogin = false
    @State private var playDownloadItem: DownloadPlayItem?
    /// 影视源地址输入框（个人版）：只存本机 UserDefaults，不进代码、不进 Git。
    @State private var sourceInput = ""
    /// 输入框聚焦位：点保存/清除时先收键盘，否则 List 里键盘未收时
    /// 那一下点按可能只用来收键盘、保存动作没触发。
    @FocusState private var sourceFieldFocused: Bool
    /// 进页时只从已保存值加载一次输入框（.task 会重跑就盖掉用户刚贴的地址）。
    @State private var sourceLoaded = false
    /// 内置源列表（没被删掉的）+ 当前在用的源 id：删/切/恢复后刷新。
    @State private var builtInList: [LibreTVSourceInfo] = []
    @State private var currentSourceID: String? = nil
    @State private var currentSourceName = ""
    /// 下载播放的会话（点下载行时新建；全屏播，关掉即停）。
    @State private var downloadSession: PlayerSession?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if api.isLoggedIn, let user = api.currentUser {
                        HStack(spacing: 14) {
                            avatarView(urlString: user.avatar ?? user.picture)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(user.displayName)
                                    .font(.headline)
                                if let email = user.email, !email.isEmpty {
                                    Text(email)
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                } else if let phone = user.phone, !phone.isEmpty {
                                    Text(phone)
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        HStack(spacing: 14) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 52))
                                .foregroundColor(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("未登录")
                                    .font(.headline)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("我的下载") {
                    if downloads.downloads.isEmpty {
                        Text("暂无下载")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(downloads.downloads) { info in
                            Button {
                                // 会话与播放项同一动作里建好，全屏页第一次渲染就有会话，
                                // 不用等 onChange（那会晚一拍，首帧是空页）。
                                let video = Video(
                                    id: info.vid, cid: nil, name: info.name, ename: nil,
                                    area: nil, year: nil, continu: nil, total: nil,
                                    isend: nil, pic: nil, type: nil, content: nil,
                                    actor: nil, director: nil, hits: nil, updated_at: nil,
                                    ischarge: nil, gold: nil)
                                let group = PlayGroup(
                                    play: info.play, play_zh: nil,
                                    single_clarity_display: nil, oid: nil, part: [info.part])
                                downloadSession = PlayerSession(video: video)
                                playDownloadItem = DownloadPlayItem(
                                    video: video, group: group, part: info.part)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(info.name)
                                            .font(.subheadline)
                                        Text("\(info.part) · \(info.quality) · \(DownloadStore.formatSize(info.size))")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle")
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .onDelete { indexSet in
                            for index in indexSet {
                                downloads.delete(downloads.downloads[index])
                            }
                        }
                    }
                }

                // 影视源：用户自己粘贴源地址，只存本机 UserDefaults，
                // 不上传、不分享、不写进代码。填了用填的（保存后立即切过去）；
                // 不填时用内置源（默认如意）；清除后回内置源。
                // 输入框里显示实际用的源。
                Section("影视源") {
                    TextField("粘贴源地址", text: $sourceInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($sourceFieldFocused)
                        .onSubmit { saveSource() }
                    HStack {
                        Button("保存") {
                            saveSource()
                        }
                        Spacer()
                        Button("清除", role: .destructive) {
                            clearSource()
                        }
                    }
                }

                // 内置源：点一行切到那个源用；点垃圾桶删掉它（删了就不再用，
                // 重启还保持删除状态）；“恢复默认”清掉自定义源 + 恢复全部
                // 被删的内置源、回到如意。“当前”标的是正在用的源。
                Section {
                    if builtInList.isEmpty {
                        Text("已全部删除")
                            .foregroundColor(.secondary)
                    }
                    ForEach(builtInList, id: \.id) { source in
                        HStack {
                            Button {
                                LibreTVSource.setActiveBuiltIn(id: source.id)
                                reloadSources()
                            } label: {
                                HStack {
                                    Text(source.name)
                                    if currentSourceID == source.id {
                                        Text("当前")
                                            .font(.caption)
                                            .fontWeight(.semibold)
                                            .foregroundColor(AnimerepTokens.accent)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Button(role: .destructive) {
                                LibreTVSource.deleteBuiltIn(id: source.id)
                                reloadSources()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Button("恢复默认") {
                        LibreTVSource.restoreDefaultSources()
                        sourceInput = LibreTVSource.effectiveBaseURL ?? ""
                        reloadSources()
                    }
                } header: {
                    Text("内置源")
                } footer: {
                    Text("当前在用：\(currentSourceName)")
                }

                Section {
                    if api.isLoggedIn {
                        // 点“退出登录”就是退出，不弹确认框。
                        Button(role: .destructive) {
                            api.logout()
                        } label: {
                            Text("退出登录")
                        }
                    } else {
                        Button {
                            showLogin = true
                        } label: {
                            Text("登录")
                        }
                    }
                }

                Section {
                    HStack {
                        Text("关于")
                        Spacer()
                        Text("limi")
                            .foregroundColor(.secondary)
                    }
                }

                // 版本号：从 Bundle 读，不写死，跟着 project.yml 走。
                Section {
                    Text(appVersionText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowBackground(Color.clear)
                }

                // 底部留白：底部是悬浮 tab 栏（不占安全区），不留白
                // 最后一行会被 tab 栏挡住，看不全。
                Section {
                    Color.clear
                        .frame(height: 96)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .navigationTitle("我的")
            .sheet(isPresented: $showLogin) {
                LoginView()
            }
            .fullScreenCover(item: $playDownloadItem) { item in
                if let session = downloadSession {
                    GeometryReader { proxy in
                        // v1.0.10：全屏帧由 PlayerView 按当前真窗口自己算。
                        PlayerView(
                            session: session,
                            isFullscreen: true,
                            screenSize: proxy.size,
                            safeAreaInsets: proxy.safeAreaInsets,
                            initialPlay: (group: item.group, part: item.part, startTime: 0),
                            stopOnDisappear: true,
                            onClose: { playDownloadItem = nil }
                        )
                    }
                    .ignoresSafeArea()
                    .statusBar(hidden: true)
                    // 下载播放也是真全屏：进页切横屏、出页回竖屏（和详情页
                    // 全屏同一套 OrientationLock；关掉即停播见 stopOnDisappear）。
                    .onAppear { OrientationLock.shared.enterFullscreen() }
                    .onDisappear { OrientationLock.shared.exitFullscreen() }
                }
            }
            .task {
                // 只加载一次：进页重跑会盖掉用户刚贴的地址。
                if !sourceLoaded {
                    sourceInput = LibreTVSource.effectiveBaseURL ?? ""
                    sourceLoaded = true
                }
                reloadSources()
                if api.isLoggedIn, api.currentUser == nil {
                    _ = try? await api.userInfo()
                }
            }
        }
    }

    /// 版本号显示：从 Bundle 读 CFBundleShortVersionString 和
    /// CFBundleVersion，不写死，跟着 project.yml 走。
    /// 格式如“limi 1.0.14（build 14）”。
    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "limi \(version)（build \(build)）"
    }

    /// 保存影视源地址：空输入即清除（清除后回内置源）；地址无效
    ///（不是 http(s) 开头）时不存。点保存就是保存，不弹提示；
    /// 输入框里留着保存后的地址，下次进页也还显示着。
    private func saveSource() {
        // 先收键盘：键盘未收时 List 里那一下点按可能只用来收键盘。
        sourceFieldFocused = false
        let raw = sourceInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            clearSource()
            return
        }
        guard LibreTVSource.normalizeBaseURL(raw) != nil else { return }
        LibreTVSource.saveBaseURL(raw)
        sourceInput = LibreTVSource.effectiveBaseURL ?? raw
        reloadSources()
    }

    private func clearSource() {
        sourceFieldFocused = false
        LibreTVSource.clearBaseURL()
        sourceInput = LibreTVSource.effectiveBaseURL ?? ""
        reloadSources()
    }

    /// 刷新内置源列表 + 当前在用的源（删/切/恢复/保存/清除后调）。
    private func reloadSources() {
        builtInList = LibreTVSource.activeBuiltInSources
        let current = LibreTVSource.currentSource
        currentSourceID = current?.id
        currentSourceName = current?.name ?? "无"
    }

    private func avatarView(urlString: String?) -> some View {
        ZStack {
            Color(white: 0.12)
            // v1.0.7：走图片缓存 + 降采样（52pt 头像不用解原图）。
            CachedImage(urlString: urlString, targetWidth: 52) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 52))
                    .foregroundColor(.secondary)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(Circle())
    }
}

/// 从“我的下载”点开离线视频时用的播放参数。
struct DownloadPlayItem: Identifiable {
    let id = UUID()
    let video: Video
    let group: PlayGroup
    let part: String
}
