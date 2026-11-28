# Firewatcher

[简体中文](README.zh-CN.md)

A local stock research workbench with an 8-bit interface. The Python backend collects Tencent Finance evidence and calculates technical indicators.

## Start

Use Node.js 22.12+ and Python 3.11–3.14.

```sh
./dev.sh build
./dev.sh backend
```

Open the [local workbench](http://127.0.0.1:8765/). With the backend running, use `./dev.sh web` or `./dev.sh frontend` to open the development server. Run `./dev.sh test` for the Python, web and Flutter checks. The original Flutter client runs with `./dev.sh classic` on macOS or `./dev.sh classic-web`.

## Workbench

- The market watchtower brings research chat, evidence, indexes, watchlist and paper holdings together. Research shortcuts use the active watchlist, a sector sample, or held symbols. The pixel scene reflects the current research stage and can be paused.
- Buy or sell in the paper ledger from an equity's quote page. The ticket prefills an available, timestamped quote and the overview shares the paper ledger's updated positions.
- Research threads have a configurable scope, evidence links, streamed replies, cancellation and follow-ups. Accounts, threads and settings are stored in the browser for the site.
- Tencent Finance provides quote snapshots, daily bars and mainland Chinese intraday bars. Configure each channel and the market-board push interval in Settings. Quote timestamps come from the provider.
- The accounts and stock pool support per-account watchlists, sector recommendations based on same-session technical evidence, and trending stocks ranked by absolute percentage move. The four sector samples are PCB, chip packaging, Ascend and home improvement.
- Quotes support mainland Chinese, Hong Kong and U.S. symbols. The intraday technical rules apply to completed mainland Chinese bars. Verified historical limit-up pools and order-size flows are unavailable from the active channels.

- Import Markdown reports in Research Space. Edit the detected sector and stock assignments, filter the library, open the corresponding mind-map nodes and add individual stocks to the current watchlist.

Rules-based research runs locally without a key. In **Settings → Model API**, choose OpenAI, DeepSeek, Ollama or an OpenAI-compatible custom endpoint. Fetch the model list or enter a model ID, then save. Settings and credentials are stored on the local backend in `data/model-settings.json`, with access restricted to its owner. `OPENAI_API_KEY` and `OPENAI_MODEL` still provide the initial OpenAI defaults. Model-assisted chat sends the question, recent conversation and public market evidence to the selected endpoint.
