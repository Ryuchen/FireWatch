# 机构研报索引

[定时采集工作流](../.github/workflows/research-index.yml) 每天北京时间 10:17 和 22:17 读取官方出版物栏目。GitHub 可能延迟调度，也可以在 Actions 中手动运行。索引有变化时，工作流会将 [reports.json](reports.json) 提交到默认分支。

来源包括美国 AQR、橡树资本、法国东方汇理、新加坡 GIC、香港金融管理局和国际清算银行。覆盖范围为[采集器](../scripts/sync_research_index.py)列出的公开栏目。按官方原文链接生成稳定标识，保留历史条目。发布日期缺失时显示首次收录日期。仓库保存题录，全文由原机构提供。

工作台「研究空间 → 机构研报」、右侧「引用研报」和 Flutter 客户端的书籍按钮共用只读接口。后端定期检查 GitHub，断网时使用下载缓存或随附索引。向 GitHub 检查更新时只下载索引文件。

技能可以调用 `GET /api/research-index?q=inflation&limit=10&offset=0` 或在对话内使用 `/reports AQR`。详见[技能调用说明](../skills/institutional-research/SKILL.md)。
