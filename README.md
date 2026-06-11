# DeepSeek Monitor

一个 DeepSeek 余额和用量监控客户端，当前包含 macOS 菜单栏版本和 Windows/Tauri 版本。

## 功能

- 显示 DeepSeek API 余额、多币种余额明细
- 接入 DeepSeek Platform 用量接口，展示今日花费、本月花费、模型 token、模型费用和近 7 日 token 趋势
- 支持手动刷新与定时刷新，刷新间隔支持 1 / 5 / 15 / 30 分钟
- macOS 版本使用 Swift + SwiftUI，运行在顶部菜单栏
- Windows 版本使用 Tauri + React，并已更新为 shadcn/ui 风格组件、Tailwind、lucide-react 图标和 Recharts 图表

## 已接入接口

余额接口：

```text
GET https://api.deepseek.com/user/balance
```

用量接口：

```text
GET https://platform.deepseek.com/api/v0/usage/amount?month={month}&year={year}
GET https://platform.deepseek.com/api/v0/usage/cost?month={month}&year={year}
```

应用会按当前年月请求 `amount` 和 `cost` 两个接口，并合并生成：

- 今日花费
- 本月花费
- 今日 token
- 本月 token
- 按模型聚合的 token 和费用
- 近 7 日 token 图表

## 凭据说明

余额接口使用 DeepSeek API Key / SK。Platform 用量接口使用 Request Headers 里的 `Authorization`，可以填写完整的 `Bearer ...`，也可以只填写 token，应用会自动补上 `Bearer` 前缀。

macOS 版本为了避免启动、刷新或打开设置时触发系统钥匙串密码弹窗，当前不会主动读取已保存的 Keychain 凭据；保存按钮仍会写入 macOS Keychain。Platform Authorization 推荐在设置窗口点击“打开登录浏览器”，通过内置 WKWebView 登录 DeepSeek，登录成功后应用会自动读取本次会话里的 `localStorage.userToken`。macOS 版本已移除“读取已保存凭据”和“从外部浏览器读取 Authorization”的入口。

Windows 版本的配置由 Tauri 后端保存。当前仍支持从本机 Chrome / Edge 本地存储中读取 `platform.deepseek.com` 的 `userToken`，也可以手动填写 Platform Authorization。

## macOS 版本

技术栈：

- Swift
- SwiftUI
- WebKit / WKWebView
- macOS Keychain

运行要求：

- macOS 13+
- Xcode 或 Command Line Tools

运行：

```shell
swift run
```

最近更新：

- 新增独立的“DeepSeek 登录浏览器”窗口，用于登录 `platform.deepseek.com`
- 内置浏览器支持登录后自动读取 Platform Authorization，兼容扫码登录和手动登录流程
- 移除启动时和外部浏览器读取 Authorization 的逻辑，减少钥匙串和浏览器权限弹窗
- 设置窗口里只保留保存、清除、打开登录浏览器等明确操作

## Windows/Tauri 版本

技术栈：

- Tauri 2
- React 19
- Vite
- Tailwind CSS
- shadcn/ui 风格组件
- lucide-react
- Recharts

运行：

```shell
cd windows-tauri
npm install
npm run tauri:dev
```

浏览器预览：

```shell
cd windows-tauri
npm run dev
```

浏览器预览模式只能查看和调试前端界面，不能调用 Tauri 后端能力，也不能读取本机浏览器 Authorization。

最近更新：

- Windows 界面已改成和 Mac 版本一致的玻璃拟态深色卡片风格
- 新增 shadcn/ui 风格的 `Button`、`Card`、`Dialog` 基础组件
- 使用 lucide-react 替换文字型操作按钮，刷新、设置、关闭等操作改为图标按钮
- 近 7 日用量图表改用 Recharts
- 支持普通浏览器预览模式，避免在浏览器里调用 Tauri `invoke` 导致报错
- 调整窗口尺寸为 `460 x 840`，保证内容展示更完整

构建安装包：

```shell
cd windows-tauri
npm run tauri:build
```

## 项目结构

```text
Package.swift
Sources/DeepSeekMenuMonitor/
  AppState.swift
  BrowserTokenReader.swift
  DeepSeekAPIClient.swift
  DeepSeekLoginBrowserView.swift
  DeepSeekMenuMonitorApp.swift
  Models.swift
  Views.swift

windows-tauri/
  package.json
  vite.config.ts
  src/
    main.tsx
    style.css
    components/ui/
    lib/
  src-tauri/
    src/lib.rs
    tauri.conf.json
```

## 后续可扩展

- macOS 转为 `.app` Bundle 并设置开机启动
- 增加余额低于阈值时的通知提醒
- 为 Windows 版本补充独立登录窗口，减少对外部浏览器本地存储的依赖
- 增加 Sparkle 或 Tauri 自动更新
