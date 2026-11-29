# Firewatcher

[中文图文指南](README.md) · [中文功能手册](README.zh-CN.md)

A local stock research workbench. The Python backend collects Tencent Finance evidence and calculates technical indicators.

**Bring Your Own Agent + Bring Your Own Key** is the [first product design principle](PRODUCT-PRINCIPLES.md). Bring portable BROKE instructions and skills, then choose the inference endpoint and credentials you control.

## Start

Use Node.js 22.12+ and Python 3.11–3.14.

```sh
./dev.sh build
./dev.sh backend
```

Open the [local workbench](http://127.0.0.1:8765/). With the backend running, use `./dev.sh web` or `./dev.sh frontend` to open the development server. Run `./dev.sh test` for the Python, web and Flutter checks. The original Flutter client runs with `./dev.sh classic` on macOS or `./dev.sh classic-web`.

## Continuous integration

GitHub Actions checks every pull request and push to `main`. The workflow runs Python 3.13 unit and integration tests and byte-compiles the backend, runs the Node.js 22 tests and Vite production build, and uses Flutter 3.50.1 to analyze, test and build the Flutter client for Web and macOS. The workflow can also be started manually from the Actions tab.

## Workbench

- The Market Catalog stores listings and board memberships in local SQLite. Concept boards are browsable, while market segments, regions and industry classifications appear in each equity's profile. Tencent Finance supplies the mainland Chinese, Hong Kong and US directories. The public US lists cover technology stocks and Chinese listings. JPX, KRX and SGX supply their respective market directories.
- Account-scoped portfolios can mix mainland Chinese, US, Hong Kong, Japanese, Korean and Singaporean stocks. Quotes retain the original currency, and a portfolio can be opened as a research scope.
- The market watchtower brings research chat, evidence, indexes, watchlist and paper holdings together. Switch between six markets for index snapshots. The radar starts or pauses automatic quote monitoring for the current watchlist. The shared research dock on the left includes model selection, scope, skills and report citations.
- Buy or sell in the paper ledger from an equity's quote page. The ticket prefills an available, timestamped quote and the overview shares the paper ledger's updated positions.
- Research threads have a configurable scope, evidence links, streamed replies, cancellation and follow-ups. Accounts, threads and settings are stored in the browser for the site.
- The default [Agent.md](Agent.md) uses the BROKE framework. Edit its structured fields in **Settings → Agent Prompt** and export the saved configuration. Model-based research and the watchtower's model summaries use the saved prompt.
- Import a public GitHub `SKILL.md` link or a local UTF-8 `SKILL.md` in **Settings → Open-source skills**. The skill library lets you inspect, enable, and select methods in the research pane. Imported skills supply text instructions to the configured model. Built-in skills run through the local evidence and rule workflows.
- Tencent Finance provides quote snapshots, daily bars and mainland Chinese intraday bars. Configure each channel and the market-board push interval in Settings. Quote timestamps come from the provider.
- The date window at the top of an equity's Market tab filters the price chart, price history and daily capital flows. Drag the chart or the date selection to pan, and drag either edge of the selection to change its dates. Use the zoom buttons or Ctrl / Command + scroll to zoom. When the chart has focus, use arrow keys to pan, + / − to zoom and End to return to the latest window.
- Draw lines and rectangles on candlestick charts. Edit mode lets you select a shape, drag it or its handles, and delete it individually. The annotation list lets you enter endpoints directly. The browser saves annotations by research account, security, period and adjustment. The price pane supports MA, EMA and Bollinger Bands. The lower pane supports volume, MACD, RSI, KDJ, ATR, OBV, Williams %R, CCI and DMI/ADX.
- Toggle Chan fractals, strokes, candidate segments and stroke-overlap zones individually. Attach the visible window and each enabled layer's count and five latest items to the research pane for local or model-based review.
- The accounts and stock pool support per-account watchlists, sector recommendations based on same-session technical evidence, and trending stocks ranked by absolute percentage move. The four sector samples are PCB, chip packaging, Ascend and home improvement.
- The workbench supports six markets. Tencent Finance supplies quotes for supported Japanese and Korean tickers, with Yahoo Finance providing supplementary quotes and unadjusted daily history for Japan, Korea and Singapore. The intraday technical rules apply to completed mainland Chinese bars.

- Import Markdown reports in Research Space. Edit the detected sector and stock assignments, filter the library, open the corresponding mind-map nodes and add individual stocks to the current watchlist.

Rules-based research runs locally without a key. In **Settings → Model API**, choose OpenAI, DeepSeek, Ollama or an OpenAI-compatible custom endpoint. Choose **添加自定义模型…** to save a named connection with its own address, credential and model ID. Fetch the model list or enter a model ID, then save. For a LAN Basalt server, enter its OpenAI-compatible base URL (for example, `http://<basalt-host>:8080/v1`) and select `Qwen3.8-Flash-Next` if the server lists it. Settings and credentials are stored on the local backend in `data/model-settings.json`, with access restricted to its owner. `OPENAI_API_KEY` and `OPENAI_MODEL` still provide the initial OpenAI defaults. Model-assisted chat sends the question, recent conversation and public market evidence to the selected endpoint.

[Institutional research index and skill API](research-index/README.md)

## Screenshots

The [illustrated guide](README.md) shows the market overview, candlestick tools and research map in a demonstration workspace.
