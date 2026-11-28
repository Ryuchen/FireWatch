---
name: institutional-research
description: 在 FireWatch 中检索机构投研出版物，获取官方原文链接，并将来源引用到研究对话。
---

通过 FireWatch 后端的只读接口查找候选研报。默认地址为 http://127.0.0.1:8765，远程部署时使用当前工作台后端。查询词可以是原文标题关键词、地区或机构名称。对英文标题使用英文关键词。

```sh
curl -fsSG http://127.0.0.1:8765/api/research-index --data-urlencode 'q=inflation' --data-urlencode 'limit=5'
```

使用返回的 institutions 获取机构列表。使用 institution 精确筛选，使用 offset 翻页。每条记录包含 id、title、institution、region、url、listing、published 和 first_seen。published 为空时只标明首次收录日期。向用户展示机构、标题和 url，保留原文标题。

在研究聊天窗口发送 `/reports inflation` 可直接调用内置检索技能。调用其他技能时，把所选结果按 `[[report:返回的id]]` 附在问题后面，每次最多八篇。后端校验标识并向模型提供对应的索引元数据。正文观点需从原文核实。
