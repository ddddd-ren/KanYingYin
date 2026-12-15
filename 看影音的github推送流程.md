# 看影音的 GitHub 推送流程

`git push` 推送代码和标签，安装包通过 GitHub Release 提供下载。本流程适用于 Windows 和 Android 手机正式版。Android TV 发布无限期暂停。

## GitHub 网页授权

1. 在实际用于发布的浏览器中打开 [看影音 Releases](https://github.com/ddddd-ren/KanYingYin/releases)，登录有仓库写权限的 GitHub 账号。由账号本人按 GitHub 提示完成双重验证。
2. 登录后在同一浏览器会话回到发布页。能打开 `Draft a new release` 表单或者现有 Release 的铅笔编辑入口，即可进入网页发布流程。使用 Codex 内置浏览器操作时，就在该浏览器里完成登录。
3. 如果页面跳转到登录页，先完成当前会话的登录。已登录却看不到新建或编辑入口时，核对当前账号和目标仓库的写权限。协作发布时，完成验证后可直接交回当前页面继续操作。

源码和标签由 Git 推送。先用 `git remote -v` 核对 `origin` 指向 `ddddd-ren/KanYingYin`，再使用本机已有的 Git 凭据。网页会话用于操作 Release，Git 推送仍按仓库的分支和标签规则执行。

## 发布清单

1. **对比版本差距。** 找到 GitHub 上一正式版标签，对照本地 `main`、标签之后的版本提交、`RELEASE_NOTES.md` 和 `lib/utils/version_history.dart`。先列出相差几代，再按最终代码确认两端各有哪些实际变化。已经撤回的改动不计入。
2. **分别升版并写说明。** Windows 和 Android 手机各自递增正式版本号，Android 同步递增 `versionCode`。核对应用版本、Windows 安装器和 Android 包配置，同步更新两端的用户弹窗、README 下载入口和 Release 正文。每个平台只写自己的实际更新，不把 Windows 功能直接算作 Android 更新，不写“测试版”或“首次正式发布”。
3. **本地打包并验证。** 先记录当前 Windows 安装状态、已安装主程序版本和旧 MSIX 是否存在。完成测试、静态分析和 Release 构建后，生成 Windows Inno Setup EXE（不生成 MSIX），核对主程序和安装器版本，将安装器复制到桌面。Android 只构建签名的 `mobile` APK/AAB，核对包名、版本、签名、ABI 并做真机验收。为每个交付文件记录大小和 SHA-256；如有缺失的构建参数或未通过的检查，不得写成已验证。
4. **推送代码和标签。** 复核本轮差异，只推送已确认的正式版提交和对应的 `vX.Y.Z` 标签。核对发布时的远端 `main` 和标签最终指向同一个发布提交。安装包作为 Release 附件上传。本仓库推送版本标签会触发 Windows 发布工作流，后续请查看该标签的 Actions 运行结果和 Release 状态。
5. **在网页发布。** 在目标标签的 Actions 运行结束后，按下方网页发布步骤创建或编辑 Release。
6. **从用户下载端复核。** 打开公开发布页，确认以正式版公开，正文中的下载文件名与 `Assets` 下的三个安装包一致。下载这些附件，核对文件名、字节数和 SHA-256。`Source code (zip)` 和 `Source code (tar.gz)` 是 GitHub 自动生成的源码压缩包。

## 网页发布步骤

1. 进入仓库的 `Releases`。已有同标签的 Release 时，点击该条目的铅笔编辑入口。新建时点击 `Draft a new release`，在 `Choose a tag` 中选中已推送的 `vX.Y.Z`。
2. 填写标题 `看影音 X.Y.Z 正式版` 和分平台更新说明。通过安装包附件区选择下表中的文件，等待上传完成。已有同名附件时先核对大小和摘要，仅补传缺少的文件。
3. 新建时可用 `Save draft` 保留草稿。确认附件和说明后，以正式版点击 `Publish release`。编辑现有条目时，点击 `Update release` 保存。若仓库启用不可变 Release，需在发布前一次附齐三个包。

## 附件与说明格式

| 用途 | GitHub 附件名（替换为对应平台版本） |
| --- | --- |
| Windows 安装程序 | `KanYingYin-<Windows版本>.exe` |
| Android 手机直接安装 | `KanYingYin-<Android版本>.apk` |
| Android 应用分发，不用于直接安装 | `KanYingYin-<Android版本>.aab` |

Release 正文依次使用 **更新内容**、**Android 版本说明：**、**Windows 版本说明：**、**下载包：** 四个加粗栏目。Android 栏写版本名和 `versionCode`，Windows 栏写应用及安装器版本。下载栏只列实际上传的文件；有影响使用的限制，就在这里说明。

## 网页上传与 Actions 的区别

本仓库的 Actions 工作流可构建并上传 Windows EXE。Android 手机 APK/AAB 通过本地构建后上传。使用网页上传本地包所需的是仓库的 Release 写权限。云端构建失败时，先检查失败原因是否也影响本地包，再根据本地包的功能和验收记录判断能否发布。需要给 Actions 配置第三方参数时，先确认参数允许随公开客户端分发，再由有权限的人员在仓库设置中配置。

**历史示例：** `v1.0.18` 通过网页上传了 Windows `1.0.18` EXE 和 Android `1.0.14` APK/AAB。该次 Windows 安装器未签名，两端未带入迅雷登录参数，Android 真机验收经用户明确同意跳过；这些限制已写入当次发布说明，**不作为以后免验收的依据**。

具体命令见[仓库发布操作清单](docs/GITHUB_RELEASE_PROCESS.md)，Android 验收项目见[手机发布验收清单](docs/testing/android-release-checklist.md)。

网页按钮和权限说明见 [GitHub 官方文档](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository)。
