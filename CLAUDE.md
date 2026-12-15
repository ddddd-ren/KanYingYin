# CLAUDE.md - 看影音项目

## 项目事实

- 工作目录为 `D:\KanYingYin`。
- 看影音面向 Windows 和 Android 手机，提供本地与个人网盘视频媒体库和播放器。
- 技术栈为 Flutter Modular 与 MobX，支持本地媒体扫描、OpenList、TMDB 元数据、字幕、硬件解码和 Anime4K。
- Dart 包名为 `kanyingyin`，Windows 包标识为 `com.kanyingyin.player`。
- Windows 正式版和测试版使用 Inno Setup EXE，Android TV 当前暂停发布。
- 应用数据保存在看影音专属目录。

## 长期约束摘要

- 不添加公共在线影视搜索、插件规则、WebView 视频解析或在线评论。
- TMDB 不可用、无 API Key 或断网时，本地扫描和播放仍可用。
- 删除媒体源、索引或缓存时不得删除用户原始视频文件。
- 修改播放器表现层时保持现有控件层级、动画时长、动画曲线和交互行为。
- Android TV 代码可以保留，但不得生成或交付 TV 产物，除非用户明确恢复发布。

## 规则入口

同目录 `AGENTS.md` 维护项目工作约束、验收条件和交付流程。本文件只提供 Claude 所需的项目事实和入口信息。当前用户指令优先于本文件和任何 Skill。默认不自动提交、推送或发布。
