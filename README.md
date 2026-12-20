# Quantum Gomoku（量子五子棋）

桌面版和网页版共用一套 TypeScript 游戏规则，规则来源于 QuizKnock 的视频。

## 目录结构

| 路径 | 用途 |
| --- | --- |
| `apps/game/` | 基于 Zig 和 Orx 的桌面客户端 |
| `apps/web/` | 基于 React、WebGL 和 WebAssembly 的网页客户端 |
| `libs/rules/` | 共享规则包 `@quantum/rules`，负责对局状态与胜负判定 |
| `libs/quickjs/` | QuickJS-NG 的 Zig 绑定和字节码编译器 `qjs-compile` |
| `libs/rules-bridge/` | 桌面版调用规则包的 Zig 接口 |
| `libs/orx/` | Orx 引擎的构建脚本和 Zig 绑定 |
| `data/` | 共享资源清单、字体和纹理，`config/` 仅供桌面版使用 |

## 准备环境

两端都需要 Node.js 22+ 和 pnpm 12（仓库固定为 `12.21.0`）。以下命令均在仓库根目录执行。

```sh
pnpm install --frozen-lockfile
```

## 桌面版

桌面版还需要 Zig 0.17.1。本仓库的 Orx 构建支持 `x86_64-windows-gnu` 和 `x86_64-linux-gnu`。
在 Ubuntu 上请安装 `libx11-dev`、`libxrandr-dev` 和 `libgl-dev`。

```sh
zig build run                    # 构建并启动游戏
zig build test                   # 运行桌面客户端及各 Zig 库的测试
zig build                        # 默认构建，输出到 zig-out/bin/
zig build -Doptimize=ReleaseSafe # 启用安全检查的优化构建
```

`zig build` 自动调用 pnpm 和 esbuild 打包 `@quantum/rules`，再用 `qjs-compile` 编译为字节码。
Zig 将字节码嵌入可执行文件。游戏运行时，`libs/rules-bridge` 调用 QuickJS-NG 执行这些字节码。

## 网页版与共享规则

网页版直接导入 `@quantum/rules`。开发、测试和构建网页时会自动编译图形模块 `graphics.wasm`。

```sh
pnpm run dev:web     # 启动 Vite 开发服务器
pnpm run typecheck   # 检查规则包和网页版的类型
pnpm test            # 运行规则包和网页版的测试
pnpm run build:rules # 单独打包规则，输出到 libs/rules/dist/
pnpm run build:web   # 构建静态站点，输出到 apps/web/dist/
```

## CI 与部署

向 `main` 推送代码或提交以 `main` 为目标的拉取请求时，[CI](.github/workflows/ci.yml) 会测试并构建两个客户端。
推送到 `main` 时，[部署工作流](.github/workflows/deploy-pages.yml) 还会将 `apps/web/dist/` 发布到 GitHub Pages。
首次部署前，请在仓库的 **Settings → Pages** 中将 **Source** 设为 **GitHub Actions**。
