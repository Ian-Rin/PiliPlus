import 'dart:async' show Timer;
import 'dart:convert' show jsonDecode;

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/common/widgets/button/icon_button.dart';
import 'package:PiliPlus/common/widgets/loading_widget/loading_widget.dart';
import 'package:PiliPlus/common/widgets/selection_text.dart';
import 'package:PiliPlus/services/logger.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/log_file.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:catcher_2/catcher_2.dart';
import 'package:catcher_2/utils/log_printer.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

const _snackBarDisplayDuration = Duration(seconds: 1);

class LogsPage extends StatefulWidget {
  const LogsPage({super.key});

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  /// One card for the entries that say the same ([LogFile.sameAs]): the newest
  /// of them, with how many there are. The newest group first.
  List<_ExpandedItem<Report>> logsContent = [];

  /// Every entry, the newest first.
  List<Report> _all = const [];

  int get _total => logsContent.fold(0, (sum, group) => sum + group.count);
  _ExpandedItem<_DeviceInfo>? _deviceInfo;
  late bool enableLog = Pref.enableLog;

  @override
  void initState() {
    _initDeviceInfo();
    getLog();
    super.initState();
  }

  void _initDeviceInfo() {
    if (Catcher2.instance case final c?) {
      _deviceInfo = _ExpandedItem((
        c.deviceParameters,
        c.applicationParameters,
        c.customParameters,
      ));
    }
  }

  Future<void> getLog() async {
    final logsPath = await LoggerUtils.getLogsPath();
    _all = (await logsPath.readAsLines()).reversed.map((i) {
      try {
        final json = jsonDecode(i);
        final report = Report.fromJson(json);
        if (json['n'] case final int n) _standsFor[report] = n;
        if (json['spread'] case final List spread) _spreadOf[report] = spread;
        return report;
      } catch (e, s) {
        return Report(
          'Parse log failed: $e\n\n\n$i',
          s,
          DateTime.now(),
          const {},
          const {},
          const {},
          null,
        );
      }
    }).toList();
    final groups = <String, _ExpandedItem<Report>>{};
    for (final log in _all) {
      final text = log.error.toString();
      groups.putIfAbsent(LogFile.sameAs(text), () => _ExpandedItem(log))
        ..count += _standsFor[log] ?? 1
        ..spread.add(text)
        ..spread.merge(_spreadOf[log]);
    }
    logsContent = groups.values.toList();
    if (mounted) {
      setState(() {});
    }
  }

  String get _info => switch (_deviceInfo?.item) {
    final info? => Report(
      '',
      null,
      DateTime(1970),
      info.$1,
      info.$2,
      info.$3,
      null,
    ).formatInfo(),
    null => '',
  };

  void _copied(String text) {
    Utils.copyText('```\n$text```', needToast: false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('复制成功'),
          duration: _snackBarDisplayDuration,
        ),
      );
    }
  }

  /// What there is, short enough to paste whatever the number of entries:
  /// how many of each group and when its last was, then the newest entry
  /// of each of the commonest groups, cut short.
  void copyOverview() {
    const most = 12;
    const longest = 1000;
    final format = DateFormatUtils.longFormatDs.format;
    final groups = List.of(logsContent)
      ..sort((a, b) => b.count.compareTo(a.count));
    final sb = StringBuffer(_info);
    if (_all.isNotEmpty) {
      sb.writeln(
        '------- 共 $_total 条，'
        '${format(_all.last.dateTime)} 到 ${format(_all.first.dateTime)} '
        '-------',
      );
    }
    for (final group in groups.take(40)) {
      final line = group.item.error.toString().trimLeft().split('\n').first;
      sb.writeln(
        '${group.count} 条，最近 ${format(group.item.dateTime)}：'
        '${line.length > 80 ? '${line.substring(0, 80)}…' : line}',
      );
    }
    if (groups.length > 40) sb.writeln('另有 ${groups.length - 40} 种');
    sb.writeln('------- 最多的几种，各自最近一条 -------');
    for (final group in groups.take(most)) {
      final text = _brief(group.item, '');
      sb
        ..write(
          text.length > longest ? '${text.substring(0, longest)}…\n' : text,
        )
        ..write(group.note.isEmpty ? '' : '（${group.note}）\n');
    }
    _copied(sb.toString());
  }

  /// The newest [most] entries (all of them without), each in short
  /// ([_brief]), under the device's and the app's description once: every
  /// entry repeated those twenty lines, and a few entries were too long to
  /// paste.
  void copyLogs([int? most]) {
    final entries = most == null ? _all : _all.take(most);
    _copied('$_info${entries.map(_brief).join('\n')}');
  }

  Future<void> clearLogs() async {
    if (await LoggerUtils.clearLogs()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('已清空'),
            duration: _snackBarDisplayDuration,
          ),
        );
        logsContent.clear();
        _all = const [];
        setState(() {});
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.viewPaddingOf(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('日志'),
        actions: [
          PopupMenuButton(
            itemBuilder: (_) => [
              if (kDebugMode)
                PopupMenuItem(
                  onTap: () => Timer.periodic(
                    const Duration(milliseconds: 3500),
                    (timer) {
                      Utils.reportError('Manual', StackTrace.current);
                      if (timer.tick > 3) {
                        timer.cancel();
                        if (mounted) getLog();
                      }
                    },
                  ),
                  child: const Text('引发错误'),
                ),
              PopupMenuItem(
                onTap: () {
                  enableLog = !enableLog;
                  GStorage.setting.put(SettingBoxKey.enableLog, enableLog);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('已${enableLog ? '开启' : '关闭'}，重启生效'),
                      duration: _snackBarDisplayDuration,
                    ),
                  );
                },
                child: Text('${enableLog ? '关闭' : '开启'}日志'),
              ),
              PopupMenuItem(
                onTap: copyOverview,
                child: const Text('复制概况'),
              ),
              PopupMenuItem(
                onTap: () => copyLogs(10),
                child: const Text('复制最近 10 条'),
              ),
              PopupMenuItem(
                onTap: copyLogs,
                child: const Text('复制全部日志'),
              ),
              PopupMenuItem(
                onTap: () =>
                    PageUtils.launchURL('${Constants.sourceCodeUrl}/issues'),
                child: const Text('错误反馈'),
              ),
              PopupMenuItem(
                onTap: clearLogs,
                child: const Text('清空日志'),
              ),
            ],
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: logsContent.isNotEmpty || _deviceInfo != null
          ? Padding(
              padding: EdgeInsets.only(
                left: padding.left + 12,
                right: padding.right + 12,
              ),
              child: CustomScrollView(
                slivers: [
                  if (_deviceInfo != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const .only(bottom: 12),
                        child: _InfoCard(info: _deviceInfo!),
                      ),
                    ),
                  SliverPadding(
                    padding: EdgeInsets.only(bottom: padding.bottom + 100),
                    sliver: SliverList.separated(
                      itemCount: logsContent.length,
                      itemBuilder: (context, index) =>
                          _ReportCard(report: logsContent[index]),
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                    ),
                  ),
                ],
              ),
            )
          : scrollableError,
    );
  }
}

/// Of an entry that stands for more after a tidying ([LogFile.tidy]): how
/// many, and where they differed.
final _standsFor = Expando<int>();
final _spreadOf = Expando<Object>();

/// `共 N 条，不同：…` of [count] entries that say what [text] says, [spread]
/// being where they differed; empty of one alone.
String _noteOf(int count, LogSpread spread, String text) {
  if (count < 2) return '';
  final differed = spread.describe(text);
  return '共 $count 条${differed.isEmpty ? '' : '，不同：$differed'}';
}

typedef _DeviceInfo = (
  Map<String, dynamic>,
  Map<String, dynamic>,
  Map<String, dynamic>,
);

class _InfoCard extends StatelessWidget {
  final _ExpandedItem<_DeviceInfo> info;

  const _InfoCard({required this.info});

  Widget _buildMapSection(
    Color color,
    String title,
    Map<String, dynamic> map,
  ) {
    if (map.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      spacing: 4,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Text(
          title,
          style: TextStyle(fontWeight: .bold, color: color, fontSize: 15),
        ),
        ...map.entries.map(
          (entry) => Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '• ${entry.key}: ',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                TextSpan(
                  text: entry.value.toString(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    return _card([
      Row(
        children: [
          Icon(
            Icons.info_outline,
            size: 22,
            color: colorScheme.primary,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '相关信息',
              style: TextStyle(fontWeight: .bold, fontSize: 15),
              maxLines: 1,
              overflow: .ellipsis,
            ),
          ),
          iconButton(
            size: 34,
            iconSize: 22,
            tooltip: '复制',
            onPressed: () {
              final report = Report(
                '',
                null,
                DateTime(1970),
                info.item.$1,
                info.item.$2,
                info.item.$3,
                null,
              ).formatInfo();
              Utils.copyText('```\n$report```', needToast: false);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('已将相关信息复制至剪贴板'),
                  duration: _snackBarDisplayDuration,
                ),
              );
            },
            icon: const Icon(Icons.copy_outlined, size: 16),
          ),
          iconButton(
            size: 34,
            iconSize: 22,
            tooltip: info.isExpanded ? '收起' : '展开',
            icon: Icon(
              info.isExpanded ? Icons.expand_less : Icons.expand_more,
            ),
            onPressed: () {
              info.isExpanded = !info.isExpanded;
              (context as Element).markNeedsBuild();
            },
          ),
        ],
      ),
      if (info.isExpanded) ...[
        _buildMapSection(colorScheme.primary, '设备信息', info.item.$1),
        _buildMapSection(colorScheme.primary, '应用信息', info.item.$2),
        _buildMapSection(colorScheme.primary, '编译信息', info.item.$3),
      ],
    ]);
  }
}

class _ReportCard extends StatelessWidget {
  final _ExpandedItem<Report> report;

  const _ReportCard({required this.report});

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    late final stackTrace = PrettyLogPrinter.formatStackString(
      report.item.stackTrace?.toString(),
      -1,
    );
    final dateTime = DateFormatUtils.longFormatDs.format(report.item.dateTime);
    return _card([
      Row(
        crossAxisAlignment: .start,
        children: [
          Expanded(
            child: Column(
              spacing: 6,
              crossAxisAlignment: .start,
              children: [
                Text(
                  report.item.error.toString(),
                  style: const TextStyle(fontWeight: .bold, fontSize: 15),
                  maxLines: 2,
                  overflow: .ellipsis,
                ),
                Text(
                  report.note.isEmpty ? dateTime : '$dateTime · ${report.note}',
                  style: TextStyle(
                    height: 1.2,
                    color: colorScheme.outline,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          iconButton(
            size: 34,
            iconSize: 22,
            tooltip: '复制',
            onPressed: () {
              Utils.copyText(
                '```\n${_brief(report.item, report.note)}```',
                needToast: false,
              );
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('已将 $dateTime 复制至剪贴板'),
                  duration: _snackBarDisplayDuration,
                ),
              );
            },
            icon: const Icon(Icons.copy_outlined, size: 16),
          ),
          iconButton(
            size: 34,
            iconSize: 22,
            tooltip: report.isExpanded ? '收起' : '展开',
            icon: Icon(
              report.isExpanded ? Icons.expand_less : Icons.expand_more,
            ),
            onPressed: () {
              report.isExpanded = !report.isExpanded;
              (context as Element).markNeedsBuild();
            },
          ),
        ],
      ),
      if (report.isExpanded) ...[
        const SizedBox(height: 16),
        Text(
          '错误详情',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: colorScheme.error,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const .all(12),
          decoration: BoxDecoration(
            color: colorScheme.surface,
            borderRadius: const .all(.circular(8)),
            border: .all(color: colorScheme.outline.withValues(alpha: 0.5)),
          ),
          child: SelectionText(
            report.item.error.toString(),
            style: TextStyle(
              fontFamily: 'Monospace',
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        // stackTrace may be null or String("null") or blank
        if (stackTrace != null && stackTrace.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            '堆栈跟踪',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: colorScheme.error,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const .all(12),
            decoration: BoxDecoration(
              color: colorScheme.surface,
              borderRadius: const .all(.circular(8)),
              border: .all(color: colorScheme.outline.withValues(alpha: 0.5)),
            ),
            child: SelectionText.rich(
              TextSpan(
                children: stackTrace
                    .map(
                      (i) => TextSpan(
                        text: '$i\n',
                        style: i.contains('(package:${Constants.appName}')
                            ? TextStyle(
                                color: colorScheme.onSurface,
                                fontWeight: .w600,
                              )
                            : TextStyle(color: colorScheme.onSurfaceVariant),
                      ),
                    )
                    .toList(),
              ),
              style: const TextStyle(fontFamily: 'Monospace', fontSize: 13),
            ),
          ),
        ],
      ],
    ]);
  }
}

/// [report] as it is copied: when and on which build, what, and the stack
/// where there is one; then [note], or without one what a tidying left of
/// the entries it stands for. Not the device's and the app's description,
/// which the card on top copies.
String _brief(Report report, [String? note]) {
  final build = report.applicationParameters['buildNumber'];
  final stack = PrettyLogPrinter.formatStackString(
    report.stackTrace?.toString(),
    -1,
  );
  final text = report.error.toString();
  note ??= _noteOf(
    _standsFor[report] ?? 1,
    LogSpread()..merge(_spreadOf[report]),
    text,
  );
  return '------- ${DateFormatUtils.longFormatDs.format(report.dateTime)}'
      '${build == null ? '' : '（$build）'} -------\n'
      '$text\n'
      '${stack == null || stack.isEmpty ? '' : '${stack.join('\n')}\n'}'
      '${note.isEmpty ? '' : '（$note）\n'}';
}

Widget _card(List<Widget> contents) {
  return Card(
    child: Padding(
      padding: const .all(12),
      child: Column(
        crossAxisAlignment: .stretch,
        children: contents,
      ),
    ),
  );
}

class _ExpandedItem<T> {
  bool isExpanded = false;
  final T item;

  /// How many entries this card stands for ([item] the newest of them),
  /// and where they differed.
  int count = 0;
  final spread = LogSpread();

  /// `共 N 条，不同：…` of a card that stands for more than one entry.
  String get note => switch (item) {
    final Report report => _noteOf(count, spread, report.error.toString()),
    _ => '',
  };

  _ExpandedItem(this.item);

  @override
  String toString() => item.toString();
}
