import 'dart:convert';
import 'dart:ui' show ImageFilter;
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
  int requestedOffset = 0;
  String? publicationError;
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
      requestedOffset = start;
      publicationError = null;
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
    if (mounted) {
      setState(() =>
          publicationError = zh ? '无法打开原文' : 'Could not open the publication');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final close = MaterialLocalizations.of(context).closeButtonLabel;
    final colors = theme.colorScheme;
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Material(
            color: colors.surface.withValues(alpha: .96),
            child: SizedBox(
              width: 620,
              height: 560,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Column(children: [
                  Row(children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(zh ? '机构研报索引' : 'Institutional research',
                            style: theme.textTheme.titleLarge),
                      ),
                    ),
                    IconButton(
                      autofocus: true,
                      icon: const Icon(Icons.close),
                      tooltip: close,
                      onPressed: () => Navigator.pop(context),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Expanded(
                    child: LayoutBuilder(builder: (context, box) {
                      final compact = box.maxHeight < 250 ||
                          MediaQuery.textScalerOf(context).scale(14) > 20;
                      final search = TextField(
                        controller: query,
                        maxLength: 200,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => load(0),
                        decoration: InputDecoration(
                          hintText:
                              zh ? '搜索标题或机构' : 'Search by title or institution',
                          prefixIcon: const Icon(Icons.search, size: 19),
                          counterText: '',
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.arrow_forward, size: 20),
                            tooltip: zh ? '搜索' : 'Search',
                            onPressed: () => load(0),
                          ),
                        ),
                      );
                      final feedback = [
                        if (busy) const LinearProgressIndicator(),
                        if (failed)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: TextButton(
                              onPressed: () => load(requestedOffset),
                              child: Text(
                                  zh ? '读取失败，重试' : 'Could not load · Retry'),
                            ),
                          ),
                        if (publicationError != null)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(publicationError!,
                                  style: TextStyle(
                                      color: theme.colorScheme.error)),
                            ),
                          ),
                      ];
                      final rows = [
                        if (!busy && !failed && this.rows.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              zh ? '没有匹配的研报' : 'No matching publications',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        for (final (index, row) in this.rows.indexed) ...[
                          if (index > 0) const Divider(height: 1),
                          _reportRow(row),
                        ],
                      ];
                      // Lucian #043 slides the active range in the pagination capsule.
                      // MIT (c) Seokwoooo · https://lucianlabs.dev/uxui-prompt/#043
                      final range =
                          '${offset + 1}–${offset + this.rows.length} / $total';
                      final pager = DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: colors.outlineVariant),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: zh ? '上一页' : 'Previous page',
                              icon: const Icon(Icons.chevron_left, size: 20),
                              onPressed: !busy && offset > 0
                                  ? () => load(offset - size)
                                  : null,
                            ),
                            Semantics(
                              container: true,
                              liveRegion: true,
                              label: range,
                              excludeSemantics: true,
                              child: ClipRect(
                                child: AnimatedSwitcher(
                                  duration:
                                      MediaQuery.disableAnimationsOf(context)
                                          ? Duration.zero
                                          : const Duration(milliseconds: 180),
                                  transitionBuilder: (child, animation) =>
                                      FadeTransition(
                                    opacity: animation,
                                    child: SlideTransition(
                                      position: Tween(
                                              begin: const Offset(.18, 0),
                                              end: Offset.zero)
                                          .animate(animation),
                                      child: child,
                                    ),
                                  ),
                                  child: Text(range,
                                      key: ValueKey(range),
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(color: colors.primary)),
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: zh ? '下一页' : 'Next page',
                              icon: const Icon(Icons.chevron_right, size: 20),
                              onPressed: !busy && offset + size < total
                                  ? () => load(offset + size)
                                  : null,
                            ),
                          ],
                        ),
                      );
                      final footer = Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: pager),
                      );
                      if (compact) {
                        return ListView(children: [
                          search,
                          const SizedBox(height: 8),
                          ...feedback,
                          ...rows,
                          if (total > 0) footer,
                        ]);
                      }
                      return Column(children: [
                        search,
                        const SizedBox(height: 8),
                        ...feedback,
                        Expanded(child: ListView(children: rows)),
                        if (total > 0) footer,
                      ]);
                    }),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _reportRow(Map<String, dynamic> row) {
    final date = row['published'] ?? row['first_seen'];
    final label = row['published'] != null
        ? (zh ? '发布' : 'Published')
        : (zh ? '收录' : 'Indexed');
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 4, right: 0),
      title: Text(row['title']),
      subtitle: Text("${row['institution']} · $label $date"),
      onTap: () => open(row['url']),
      trailing: IconButton(
        icon: const Icon(Icons.format_quote),
        tooltip: zh ? '引用到对话' : 'Cite in chat',
        onPressed: () =>
            Navigator.pop(context, "《${row['title']}》[[report:${row['id']}]]"),
      ),
    );
  }
}
