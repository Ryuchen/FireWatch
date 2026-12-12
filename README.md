# FireWatch · 吹哨人

FireWatch 把一项证券研究从“看见价格”延伸到“复核判断”。每个账户都有自己的跟踪记录和模拟账本。行情、已收盘 K 线和模拟成交都要结合数据来源、交易日与复权口径理解。系统不向券商发送真实订单。

[![CI](https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml/badge.svg?branch=develop)](https://github.com/Ryuchen/FireWatch/actions/workflows/ci.yml) · [架构](docs/architecture.md) · [设计规范](DESIGN.md) · [贡献指南](CONTRIBUTING.md)

## 走完一轮研究

1. **选市场和账户。** 工作台覆盖 A 股、美股、港股、日股、韩股与新加坡市场。先确认交易日和市场时区，再从概念板块或筛选结果选出观察对象。
2. **核实数据。** 核对报价时间与供应源。盘中快照与已完成的日线可能不同，比较历史走势时保持复权口径一致。
3. **回看资料。** [研究索引](research-index/)收录机构出版物的书目信息。通过原始出处查阅正文。内置助手用 BROKE 模板组织研究背景、角色、目标与预期结果。
4. **复盘模拟成交。** 在同一账户中核对持仓和成交记录。模拟账本记录假设下的结果，不能据此推断真实成交质量。

## 本地启动

准备 Python 3.13、Node.js 22。经典客户端另需 Flutter 3.50 stable。从仓库根目录在两个终端分别启动 API 和 Web 工作台。

```bash
./dev.sh backend
```

```bash
./dev.sh web
```

API 默认监听 `127.0.0.1:8765`。打开 Vite 输出的本机地址，工作台会代理 `/api` 与 `/health`。若页面可见而行情为空，先检查 API 健康状态，再核对数据源配置和查询日期。环境变量由启动进程提供，配置项见 [环境模板](.env.example)，不会自动加载本地 `.env`。

| 任务 | 入口 | 检查重点 |
|---|---|---|
| 调试行情与存储 | [apps/api](apps/api/) | FastAPI、数据源切换、账户数据、研究索引 |
| 构建工作台 | `./dev.sh build` | [apps/web](apps/web/) 的静态产物由 API 提供 |
| 运行经典客户端 | `./dev.sh classic` | [apps/flutter](apps/flutter/) 的桌面界面，浏览器版使用 `classic-web` |
| 运行本地检查 | `./dev.sh test` | 后端依赖约束、Web 测试与构建、Flutter 检查 |

## 维护与发布

开发从 `develop` 建立 `feature/*` 分支。PR 通过 `gate` 后合入 `develop`，完成集成与打包验证后再通过 PR 进入 `main`。`legacy` 保存本次分支整理前的稳定版。详见[分支决策](docs/adr/0001-branch-workflow-and-release-gates.md)和 [CI](.github/workflows/ci.yml)。

[脚本目录](scripts/)与研究索引保留在根目录。定时任务和后端原始文件链接都依赖这些位置。调整路径前请查阅[仓库布局决策](docs/adr/0004-apps-monorepo-layout.md)。漏洞报告按[安全说明](SECURITY.md)处理，勿在公开工单附带数据源密钥或账户资料。

[Apache License 2.0](LICENSE) · © 2026 Ryuchen.
