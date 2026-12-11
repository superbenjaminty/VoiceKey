# 语音键（VoiceKey）

一个只做一件事的 iOS 自定义键盘：**点麦克风开始录音，再点一下结束，把服务端返回的文字插到光标处**。
没有字母键，转写和润色全在你自己的服务端完成。

客户端不参与任何识别决策，流水线只有五步：

```
录 WAV → POST /v1/audio/transcriptions → 取 JSON 里的 text → insertText → 结束
```

---

## 一、环境

- iPhone：**iOS 16.0 及以上**（部署目标已设 16.0，iPhone 11 Pro Max 不用升级）
- 编译：Xcode 14 或 15
- 安装：**巨魔（TrollStore）直接装，免签名、不过期、不要开发者账号**

## 二、编译与安装

**云端出包（推荐，对本地 CPU 无要求）**：推到 main 分支或手动触发 `build-ipa` workflow，
macOS runner 会编好未签名 ipa 放在 Actions 的 Artifacts 里，下载后 TrollStore 直接装。

**本地编译**：

```bash
brew install xcodegen
xcodegen generate
open VoiceKey.xcodeproj
```

Xcode 里两个 target（`VoiceKey`、`VoiceKeyboard`）选同一个 Team，Scheme 的 Build Configuration 改 Release，然后 `Product > Archive`。

打 ipa：

```bash
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/VoiceKey.app Payload/
zip -qr VoiceKey.ipa Payload
```

传到手机，TrollStore → Install IPA。`/.github/workflows/build.yml` 也能在 GitHub 上直接出未签名 ipa。

## 三、App 里只填两样

1. **网关地址**：`http://主机:8080`（路径自动补 `/v1/audio/transcriptions`，填完整端点也认）
2. **Token**：只有服务端设了 `DICTION_GATEWAY_AUTH: required` 才需要

交互开关两个：`按住说话`（默认关闭 = 点击式）、`只复制到剪贴板`（少数 App 不吃插入时用）。

配置存在 App Group `group.com.voicekey.app` 里，巨魔装的应用保留 entitlements，一般直接共享给键盘。
如果签名阶段因为 App Group 报错，把 `project.yml` 里两个 target 的 `entitlements:` 删掉，改用 `Shared/Settings.swift` 顶部的 `BuildConfig` 写死地址即可（那时改地址要重新编译）。

## 四、服务端要保证的（跟客户端无关）

这些都在 gateway 那边，客户端一句话都不问：

1. **中文必须让网关用 Whisper**。compose 默认 `DEFAULT_MODEL: parakeet-v3`，Parakeet 只覆盖 25 种欧洲语言。中文要么在 `.env` 写 `DEFAULT_MODEL=small` 并 `docker compose --profile small up -d`，要么接受 Parakeet 下的乱码。
2. **鉴权默认不拦**。`DICTION_GATEWAY_AUTH` 缺省 `optional`，不带 Authorization 也能调；要收紧就设 `required`，key 用 `docker exec diction-gateway gateway auth` 重新打印后填到 App。
3. **`TEXT_ROUTES_OPEN` 跟转写无关**。它只放行 `/v1/text/*`，转写路由默认就开着。
4. **LLM 清理是内联的**。配了 `LLM_BASE_URL` / `LLM_MODEL`，网关在转写返回前就把口水词、标点处理掉，客户端拿到的已经是润色结果。
5. 语言提示：客户端固定发 `language=zh`（在 `BuildConfig.language` 里改，留空则让服务端自己判断）。这只是个 hint，不改变路由。

## 五、手机上开起来

1. 打开「语音键」App → 允许麦克风
2. 填地址 → 用「自测」录一段，确认能出字
3. 设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 选「语音键」
4. 点进「语音键」，打开 **允许完全访问**（不开就没有网络权限）
5. 任意输入框 → 地球键切过去 → 点麦克风说话 → 再点一下结束

说完文字自动插到光标处；要打字就再点地球键切回元书。

## 六、实现上的几个取舍

- **录音直接写文件**，不在内存里攒 PCM。键盘扩展内存上限只有几十 MB，这条路能活下来。格式是 16 kHz 单声道 PCM16 WAV，正好是 ASR 最省事的输入。
- **失败就把服务端原话显示出来**（状态：`服务端 400：{"error":...}`），不翻译成模糊提示——方便你直接对着网关日志排障。
- **麦克风权限挂在容器 App 上**，键盘扩展自己弹不出权限框，所以必须先在 App 里授权一次。
- **超时 60 秒**，够长句子；网关那边转写通常几秒。

## 七、已知限制

- 录音时宿主 App 的音乐/视频会被打断，结束后恢复。
- 不能跨 App 悬浮：iOS 沙盒没这个能力，形态只能是键盘。
- 依赖网络；要完全离线得换成端侧 CoreML 模型，那是另一个版本的事。
- 巨魔只解决安装，不解决系统 API 限制。
