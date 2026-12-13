part of 'main.dart';

extension _ResearchContent on _Desk {
  Future<void> ask(String value) async {
    final q = value.trim();
    if (busy || q.isEmpty) return;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final history = messages
        .skip(messages.length > 12 ? messages.length - 12 : 0)
        .where((m) => m['content']!.isNotEmpty)
        .toList();
    editor.clear();
    updateState(() {
      busy = true;
      err = '';
      modelUnavailable = false;
      researchStopped = false;
      messages.addAll([
        {'role': 'user', 'content': q},
        {'role': 'assistant', 'content': ''}
      ]);
    });
    bottom(force: true);
    WebSocketChannel? connection;
    try {
      final ws = WebSocketChannel.connect(socketUri('chat'));
      connection = chat = ws;
      await ws.ready.timeout(const Duration(seconds: 8));
      if (!mounted || chat != ws) return;
      ws.sink.add(jsonEncode({
        'type': 'ask',
        'id': id,
        'message': q,
        'locale': Localizations.localeOf(context).languageCode,
        'symbols': [
          if (active != null) active,
          for (final stock in watch)
            if (stock.symbol != active) stock.symbol,
        ],
        'history': history
      }));
      bool finished = false;
      await for (final event
          in ws.stream.timeout(const Duration(seconds: 75))) {
        if (!mounted || chat != ws) return;
        final f = jsonDecode(event as String);
        if (f is! Map || f['id'] != id) continue;
        if (f['type'] == 'error') {
          err = '${f['error'] ?? l.requestFailed}';
          modelUnavailable = f['code'] == 'model_unavailable';
          finished = true;
          break;
        }
        if (f['type'] == 'done') {
          finished = true;
          break;
        }
        if (f['type'] == 'delta') {
          updateState(() => messages.last['content'] =
              '${messages.last['content']}${f['text'] ?? ''}');
          bottom();
        }
      }
      if (!finished && mounted && chat == ws) err = l.connectionClosed;
    } catch (_) {
      if (mounted && chat == connection) err = l.connectionFailed;
    } finally {
      unawaited(connection?.sink.close());
      if (mounted && chat == connection) {
        chat = null;
        updateState(() => busy = false);
        bottom();
      }
    }
  }

  void _stopResearch() {
    final connection = chat;
    updateState(() {
      chat = null;
      busy = false;
      researchStopped = true;
      if (messages.isNotEmpty &&
          messages.last['role'] == 'assistant' &&
          messages.last['content']!.isEmpty) {
        messages.removeLast();
      }
    });
    unawaited(connection?.sink.close());
    editorFocus.requestFocus();
  }

  Future<void> openReports() async {
    final endpoint =
        Uri.parse('${base.replaceFirst(RegExp(r'/$'), '')}/api/research-index');
    final ref = await showDialog<String>(
        context: context, builder: (_) => ReportLibrary(endpoint: endpoint));
    if (!mounted || ref == null) return;
    final draft = editor.text;
    final text = draft.contains(ref)
        ? draft
        : [draft.trimRight(), ref].where((s) => s.isNotEmpty).join('\n');
    if (text.length > 3000 ||
        RegExp(r'\[\[report:').allMatches(text).length > 8) {
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(zh
              ? '请缩短问题，每个问题最多引用 8 篇。'
              : 'Shorten the question or use at most eight references.')));
      return;
    }
    openResearch();
    editor.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
    editorFocus.requestFocus();
  }

  Widget _researchMarket() {
    final symbol = active;
    if (symbol == null) return ListTile(title: Text(l.noSelectedStock));
    final quote = quotes[symbol];
    final change = quote?['change_pct'];
    final values = trace[symbol] ?? const <double>[];
    final ticker = tickerLabel(symbol);
    final name = label(symbol);
    final type = Theme.of(context).textTheme;
    final muted = type.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    final cached = quote != null && (quote['stale'] == true || !connected);
    return ExpansionTile(
      key: const PageStorageKey('research-quote'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      expandedAlignment: AlignmentDirectional.centerStart,
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text(name == ticker ? name : '$name · $ticker',
          style: type.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
      subtitle: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (quote == null)
            Text(connected ? l.waitingQuote : l.noQuote, style: muted)
          else ...[
            Text("${numText(quote['price'])} ${currencyOf(symbol)}",
                style: type.bodySmall?.merge(_numbers)),
            Text(
                change is num
                    ? '${change > 0 ? '+' : ''}${numText(change)}%'
                    : '—',
                style: muted?.merge(_numbers).copyWith(
                      color: _quoteColor(colors, change is num ? change : null),
                    )),
            if (cached) Text(l.cached, style: muted),
          ],
        ],
      ),
      children: [
        if (values.length >= 2)
          SizedBox(
            height: 66,
            width: double.infinity,
            child: PriceTrace(
                key: ValueKey(symbol), values: values, color: colors.primary),
          ),
        if (quote != null)
          Text(
              '${quote['source'] ?? l.unknownSource} · ${quote['as_of'] ?? l.unknownTime}',
              style: muted),
      ],
    );
  }

  Widget _researchStarter(TextTheme type) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(l.researchTitle,
                style:
                    type.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(height: 8),
          Text(l.researchDescription,
              style: type.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
          const SizedBox(height: 14),
          for (final question in [l.askTrend, l.askCompare, l.askFlows])
            TextButton.icon(
              style: TextButton.styleFrom(
                  alignment: AlignmentDirectional.centerStart),
              onPressed: () {
                if (editor.text.trim().isEmpty) {
                  editor.value = TextEditingValue(
                    text: question,
                    selection: TextSelection.collapsed(offset: question.length),
                  );
                }
                editorFocus.requestFocus();
              },
              icon: const Icon(Icons.north_west, size: 15),
              label: Text(question),
            ),
        ],
      );

  Widget _researchMessage(
      Map<String, String> message, double width, TextTheme type) {
    final content = message['content']!;
    final fromUser = message['role'] == 'user';
    final textStyle = type.bodyLarge?.copyWith(height: fromUser ? 1.4 : 1.6);
    if (fromUser) {
      return Align(
        alignment: AlignmentDirectional.centerEnd,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Semantics(
                container: true,
                label: l.you,
                child: Text(content,
                    style:
                        textStyle?.copyWith(color: colors.onPrimaryContainer)),
              ),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 5, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.productName,
              style:
                  type.labelMedium?.copyWith(color: colors.onSurfaceVariant)),
          const SizedBox(height: 6),
          if (content.isEmpty)
            busy && identical(message, messages.last)
                ? _ReadingStatus(l.reading)
                : Text(l.noAnalysis,
                    style: type.bodyMedium
                        ?.copyWith(color: colors.onSurfaceVariant))
          else
            Text(content, style: textStyle),
        ],
      ),
    );
  }

  Future<void> _openResearchSettings() async {
    try {
      if (await launchUrl(Uri.parse(base).replace(fragment: 'model-settings'),
          mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Keep failure next to the configuration action.
    }
    if (mounted) updateState(() => err = '$err ${l.openWebFailed}');
  }

  Widget _researchComposer(bool wide, int count) {
    final type = Theme.of(context).textTheme;
    // Lucian #452 keeps attachments and submit in the prompt box toolbar.
    // MIT (c) Seokwoooo · https://lucianlabs.dev/uxui-prompt/#452
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (err.isNotEmpty || researchStopped)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(err.isNotEmpty ? err : l.researchStopped,
                  style: type.bodySmall?.copyWith(
                    color: err.isEmpty ? colors.onSurfaceVariant : colors.error,
                  )),
            ),
          ),
        if (err.isNotEmpty && modelUnavailable)
          TextButton.icon(
            onPressed: _openResearchSettings,
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text(l.openWebWorkbench),
          ),
        ListenableBuilder(
          listenable: editorFocus,
          builder: (context, child) => DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border.all(
                color: editorFocus.hasFocus
                    ? colors.primary
                    : colors.outlineVariant,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: child,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 6, 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: editor,
                  focusNode: editorFocus,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 3000,
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: l.prompt,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.fromLTRB(9, 12, 9, 8),
                  ),
                ),
                Row(
                  children: [
                    if (wide)
                      TextButton.icon(
                        onPressed: openReports,
                        icon:
                            const Icon(Icons.library_books_outlined, size: 16),
                        label: Text(l.citeReport),
                      )
                    else
                      IconButton(
                        onPressed: openReports,
                        tooltip: l.citeReport,
                        icon:
                            const Icon(Icons.library_books_outlined, size: 18),
                      ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: editor,
                          builder: (context, value, _) {
                            final reports = RegExp(r'\[\[report:')
                                .allMatches(value.text)
                                .length;
                            return Wrap(
                              alignment: WrapAlignment.end,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                if (reports > 0)
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.primaryContainer,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 7, vertical: 3),
                                      child: Text(l.draftReports(reports),
                                          style: type.labelSmall?.copyWith(
                                              color:
                                                  colors.onPrimaryContainer)),
                                    ),
                                  ),
                                Text(l.researchScope(count),
                                    textAlign: TextAlign.end,
                                    style: type.bodySmall?.copyWith(
                                        color: colors.onSurfaceVariant)),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                    if (busy)
                      Tooltip(
                        message: l.stopResearch,
                        excludeFromSemantics: true,
                        child: IconButton.filledTonal(
                          onPressed: _stopResearch,
                          icon: Icon(Icons.stop,
                              size: 19, semanticLabel: l.stopResearch),
                        ),
                      )
                    else
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: editor,
                        builder: (context, value, _) => Tooltip(
                          message: l.send,
                          excludeFromSemantics: true,
                          child: IconButton.filled(
                            onPressed: value.text.trim().isEmpty
                                ? null
                                : () => unawaited(ask(value.text)),
                            icon: Icon(Icons.arrow_upward,
                                size: 18, semanticLabel: l.send),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _researchPanel(bool roomy) {
    final type = Theme.of(context).textTheme;
    final gutter = roomy ? 24.0 : 16.0;
    final count = {
      if (active != null) active,
      for (final stock in watch) stock.symbol
    }.length;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: LayoutBuilder(builder: (context, box) {
          final bubbleWidth = (box.maxWidth - 2 * gutter) * .83;
          return Column(children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: _researchMarket(),
            ),
            const Divider(height: 1),
            Expanded(
              child: SelectionArea(
                child: ListView.separated(
                  key: const PageStorageKey('research-transcript'),
                  controller: scroll,
                  padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 16),
                  itemCount: messages.isEmpty ? 1 : messages.length,
                  separatorBuilder: (_, index) => const SizedBox(height: 16),
                  itemBuilder: (_, index) => messages.isEmpty
                      ? _researchStarter(type)
                      : _researchMessage(messages[index], bubbleWidth, type),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 12),
              child: _researchComposer(roomy, count),
            ),
          ]);
        }),
      ),
    );
  }

  Widget _researchDrawer(double screenWidth, bool wide) {
    final width = (screenWidth - (wide ? 280 : 24))
        .clamp(0, wide ? 680.0 : 540.0)
        .toDouble();
    final close = MaterialLocalizations.of(context).closeButtonLabel;
    final heading = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 5, 6, 5),
      child: Row(children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(l.researchDrawerLabel,
                style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        if (account != null) ...[
          PopupMenuButton<String>(
            tooltip: l.watchlist,
            icon: const Icon(Icons.bookmark_border, size: 20),
            initialValue: active,
            enabled: watch.isNotEmpty,
            onSelected: (symbol) => openStock(symbol),
            itemBuilder: (_) => [
              for (final stock in watch)
                PopupMenuItem(
                  value: stock.symbol,
                  child: Text(label(stock.symbol, savedName: stock.name)),
                ),
            ],
          ),
          IconButton(
            tooltip: l.addSymbol,
            onPressed: savingAccount ? null : add,
            icon: const Icon(Icons.add, size: 20),
          ),
        ],
        IconButton(
          autofocus: true,
          tooltip: close,
          onPressed: closeResearch,
          icon: const Icon(Icons.close, size: 20),
        ),
      ]),
    );
    return Drawer(
      width: width,
      backgroundColor: colors.surface,
      semanticLabel: l.researchDrawerLabel,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadiusDirectional.horizontal(start: Radius.circular(12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () {
            unawaited(Navigator.of(context).maybePop());
          },
        },
        child: SafeArea(
          child: Column(children: [
            if (wide)
              heading
            else
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragEnd: (details) {
                  if ((details.primaryVelocity ?? 0) > 160) closeResearch();
                },
                child: heading,
              ),
            const Divider(height: 1),
            Expanded(child: _researchPanel(width >= 560)),
          ]),
        ),
      ),
    );
  }
}
