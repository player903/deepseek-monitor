# DeepSeekMenuMonitor

一个原生 macOS 菜单栏 DeepSeek 用量监控客户端，使用 Swift + SwiftUI 从零创建。

## 功能

- macOS 顶部菜单栏显示 DeepSeek 余额
- 点击菜单栏查看余额详情
- API Key 存入 macOS Keychain
- 支持手动刷新与定时刷新
- 显示 DeepSeek 官方余额接口返回的多币种余额
- 接入 DeepSeek Platform 用量接口，展示今日花费、本月花费、模型 token、模型费用和近 7 日 token 图表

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

接口实现位于：

```text
Sources/DeepSeekMenuMonitor/DeepSeekAPIClient.swift
```

## 运行

确保 macOS 13+，并安装 Xcode 或 Command Line Tools。

```shell
swift run
```

首次运行后，顶部菜单栏会出现 DeepSeek 图标/文字，点击后输入 API Key 并保存。

## 项目结构

```text
Package.swift
Sources/DeepSeekMenuMonitor/
  AppState.swift
  DeepSeekAPIClient.swift
  DeepSeekMenuMonitorApp.swift
  Models.swift
  Views.swift
```

## 后续可扩展

- 转为 `.app` Bundle 并设置开机启动
- 增加通知提醒：余额低于阈值时提醒
- 若官方开放用量接口，接入今日消费和模型明细
- 增加 Sparkle 自动更新