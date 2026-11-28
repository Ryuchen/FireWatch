import 'dart:convert';
// Match the Material API used by the supported Flutter versions.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

class ReportLibrary extends StatefulWidget {
  const ReportLibrary({super.key, required this.endpoint});
  final Uri endpoint;

  @override
  State<ReportLibrary> createState() => _ReportLibraryState();
}

class _ReportLibraryState extends State<ReportLibrary> {
  final query = TextEditingController();
  final client = http.Client();
  static const size = 12;
  int offset = 0, total = 0, generation = 0;
  bool busy = true, failed = false;
  List<Map<String, dynamic>> rows = [];

  bool get zh => Localizations.localeOf(context).languageCode == 'zh';

  @override
  void initState() {
    super.initState();
    load(0);
  }

  @override
  void dispose() {
    client.close();
    query.dispose();
    super.dispose();
  }

  Future<void> load(int start) async {
    final id = ++generation;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final uri = widget.endpoint.replace(queryParameters: {
        'q': query.text.trim(),
        'offset': '$start',
        'limit': '$size',
      });
      final response =
          await client.get(uri).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException();
      final page = jsonDecode(utf8.decode(response.bodyBytes));
      if (!mounted || id != generation) return;
      setState(() {
        rows = List<Map<String, dynamic>>.from(page['items']);
        offset = start;
        total = page['total'] as int;
        busy = false;
      });
    } catch (_) {
      if (mounted && generation == id)
        setState(() {
          busy = false;
          failed = true;
        });
    }
  }

  Future<void> open(String url) async {
    try {
      if (await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication))
        return;
    } catch (_) {/* Report the failed handoff inside the dialog. */}
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(zh ? '无法打开原文' : 'Could not open the publication')));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(zh ? '机构研报索引' : 'Institutional research'),
      content: SizedBox(
          width: 600,
          height: 480,
          child: Column(children: [
            TextField(
                controller: query,
                maxLength: 200,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => load(0),
                decoration: InputDecoration(
                    labelText:
                        zh ? '搜索标题或机构' : 'Search by title or institution',
                    counterText: '',
                    suffixIcon: IconButton(
                        icon: const Icon(Icons.search),
                        tooltip: zh ? '搜索' : 'Search',
                        onPressed: () => load(0)))),
            Expanded(
                child: busy
                    ? const Center(child: CircularProgressIndicator())
                    : failed
                        ? Center(
                            child: TextButton(
                                onPressed: () => load(0),
                                child: Text(
                                    zh ? '读取失败，重试' : 'Could not load · Retry')))
                        : rows.isEmpty
                            ? Center(
                                child: Text(zh
                                    ? '没有匹配的研报'
                                    : 'No matching publications'))
                            : ListView.separated(
                                itemCount: rows.length,
                                separatorBuilder: (context, index) =>
                                    const Divider(height: 1),
                                itemBuilder: (context, i) {
                                  final row = rows[i];
                                  final date =
                                      row['published'] ?? row['first_seen'];
                                  final label = row['published'] != null
                                      ? (zh ? '发布' : 'Published')
                                      : (zh ? '收录' : 'Indexed');
                                  return ListTile(
                                      title: Text(row['title']),
                                      subtitle: Text(
                                          "${row['institution']} · $label $date"),
                                      onTap: () => open(row['url']),
                                      trailing: IconButton(
                                          icon: const Icon(Icons.format_quote),
                                          tooltip:
                                              zh ? '引用到对话' : 'Cite in chat',
                                          onPressed: () => Navigator.pop(
                                              context,
                                              "《${row['title']}》[[report:${row['id']}]]")));
                                })),
            if (!busy && !failed && total > 0)
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                Text('${offset + 1}–${offset + rows.length} / $total'),
                IconButton(
                    tooltip: zh ? '上一页' : 'Previous page',
                    icon: const Icon(Icons.chevron_left),
                    onPressed: offset > 0 ? () => load(offset - size) : null),
                IconButton(
                    tooltip: zh ? '下一页' : 'Next page',
                    icon: const Icon(Icons.chevron_right),
                    onPressed: offset + size < total
                        ? () => load(offset + size)
                        : null),
              ])
          ])),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel))
      ],
    );
  }
}
