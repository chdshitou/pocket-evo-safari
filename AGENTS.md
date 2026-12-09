# 项目版本约定

Safari 项目版本从 1.0 开始，独立于 `pocket-evo-extension` 的版本序列。每次发布或修改 Safari 版本时，以本项目 `VERSION` 和 `CHANGELOG.md` 为依据递增，保持 Xcode 项目和打包产物的版本一致；不要套用扩展源码的 1.6.x 版本号。

用户要求每次插件优化完成后主动构建并安装 Safari 插件，检查实际安装版本和资源，不必等待用户再次提醒。
