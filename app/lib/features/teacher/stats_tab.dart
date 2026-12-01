import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/app_user.dart';
import '../../models/group_model.dart';
import '../../models/presence_model.dart';
import '../../models/subject_model.dart';
import '../academics/academics_provider.dart';
import '../sessions/session_provider.dart';
import 'csv_export_service.dart';

enum StatsTimeframe {
  all('All'),
  days30('30d'),
  days7('7d');

  final String label;
  const StatsTimeframe(this.label);
}

class StatsTab extends ConsumerStatefulWidget {
  const StatsTab({super.key});

  @override
  ConsumerState<StatsTab> createState() => _StatsTabState();
}

class _StatsTabState extends ConsumerState<StatsTab> {
  String? _selectedGroupId;
  String? _selectedSubjectId;
  StatsTimeframe _timeframe = StatsTimeframe.all;
  bool _isExporting = false;

  Future<void> _exportCsv({
    required BuildContext buttonContext,
    required String groupLabel,
    required String subjectLabel,
    required double overallRate,
    required List<StudentAttendanceStat> studentStats,
    required List<SessionAttendanceStat> sessionStats,
  }) async {
    final box = buttonContext.findRenderObject() as RenderBox?;
    final origin =
    box != null ? box.localToGlobal(Offset.zero) & box.size : null;

    setState(() => _isExporting = true);
    try {
      await CsvExportService.exportGroupSummaryCsv(
        shareOrigin: origin,
        groupLabel: groupLabel,
        subjectLabel: subjectLabel,
        timeframeLabel: _timeframe.label,
        overallRate: overallRate,
        studentStats: studentStats,
        sessionStats: sessionStats,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('CSV export failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final sessionsAsync = ref.watch(teacherSessionsProvider);
    final groups =
        ref.watch(teacherGroupsProvider).value ?? const <GroupModel>[];
    final subjects =
        ref.watch(teacherSubjectsProvider).value ?? const <SubjectModel>[];

    final groupMap = {for (final g in groups) g.id: g};
    final subjectMap = {for (final s in subjects) s.id: s};

    return sessionsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Could not load statistics: $err',
            textAlign: TextAlign.center,
            style: TextStyle(color: colorScheme.error),
          ),
        ),
      ),
      data: (allSessions) {
        final sessionGroupIds = {for (final s in allSessions) s.groupId};
        final filterGroups = groups
            .where((g) => !g.isArchived || sessionGroupIds.contains(g.id))
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name));

        final activeGroupId =
        filterGroups.any((g) => g.id == _selectedGroupId)
            ? _selectedGroupId
            : null;

        final groupScopedSessions = activeGroupId == null
            ? allSessions
            : allSessions.where((s) => s.groupId == activeGroupId).toList();

        final sessionSubjectIds = {
          for (final s in groupScopedSessions) s.subjectId,
        };
        final filterSubjects = subjects
            .where((s) => !s.isArchived || sessionSubjectIds.contains(s.id))
            .toList()
          ..sort((a, b) => a.code.compareTo(b.code));

        final activeSubjectId =
        filterSubjects.any((s) => s.id == _selectedSubjectId)
            ? _selectedSubjectId
            : null;

        final now = DateTime.now();
        final cutoff = switch (_timeframe) {
          StatsTimeframe.all => null,
          StatsTimeframe.days30 => now.subtract(const Duration(days: 30)),
          StatsTimeframe.days7 => now.subtract(const Duration(days: 7)),
        };

        final matchingSessions = groupScopedSessions.where((s) {
          if (activeSubjectId != null && s.subjectId != activeSubjectId) {
            return false;
          }
          if (cutoff != null) {
            final dt = s.openedAt;
            if (dt == null || dt.isBefore(cutoff)) return false;
          }
          return true;
        }).toList();

        final closedSessions =
        matchingSessions.where((s) => !s.isOpen).toList();
        final openCount = matchingSessions.where((s) => s.isOpen).length;

        final groupIdsNeeded = activeGroupId != null
            ? {activeGroupId}
            : {for (final s in closedSessions) s.groupId};

        final studentsByGroup = <String, List<AppUser>>{};
        for (final gid in groupIdsNeeded) {
          studentsByGroup[gid] =
              ref.watch(groupStudentsProvider(gid)).value ?? const <AppUser>[];
        }

        final presencesBySession = <String, List<PresenceModel>>{};
        for (final s in closedSessions) {
          presencesBySession[s.id] =
              ref.watch(sessionPresencesProvider(s.id)).value ??
                  const <PresenceModel>[];
        }

        final chronoSessions = [...closedSessions]..sort((a, b) {
          final aTime = a.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          final bTime = b.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          return aTime.compareTo(bTime);
        });

        var totalPresentSlots = 0;
        var totalExpectedSlots = 0;
        final sessionStats = <SessionAttendanceStat>[];

        for (final s in chronoSessions) {
          final roster = studentsByGroup[s.groupId] ?? const <AppUser>[];
          final presences =
              presencesBySession[s.id] ?? const <PresenceModel>[];
          final presentCount = presences.length;
          final expectedCount = roster.isNotEmpty
              ? math.max(roster.length, presentCount)
              : presentCount;

          totalPresentSlots += presentCount;
          totalExpectedSlots += expectedCount;

          final grp = groupMap[s.groupId];
          final sub = subjectMap[s.subjectId];
          sessionStats.add(
            SessionAttendanceStat(
              session: s,
              groupName: grp == null
                  ? s.groupId
                  : (grp.isArchived ? '${grp.name} (Archived)' : grp.name),
              subjectLabel: sub == null
                  ? s.subjectId
                  : (sub.isArchived
                  ? '${sub.code} · ${sub.name} (Archived)'
                  : '${sub.code} · ${sub.name}'),
              presentCount: presentCount,
              expectedCount: expectedCount,
            ),
          );
        }

        final overallRate = totalExpectedSlots > 0
            ? (totalPresentSlots / totalExpectedSlots) * 100.0
            : 0.0;

        final studentStats = <StudentAttendanceStat>[];
        for (final gid in groupIdsNeeded) {
          final roster = studentsByGroup[gid] ?? const <AppUser>[];
          final groupSessions =
          chronoSessions.where((s) => s.groupId == gid).toList();
          final grp = groupMap[gid];
          final grpName = grp == null
              ? gid
              : (grp.isArchived ? '${grp.name} (Archived)' : grp.name);

          for (final student in roster) {
            var presentInGroup = 0;
            for (final s in groupSessions) {
              final presences =
                  presencesBySession[s.id] ?? const <PresenceModel>[];
              if (presences.any((p) => p.studentId == student.uid)) {
                presentInGroup++;
              }
            }
            studentStats.add(
              StudentAttendanceStat(
                student: student,
                groupName: grpName,
                presentCount: presentInGroup,
                totalSessions: groupSessions.length,
              ),
            );
          }
        }

        studentStats.sort((a, b) {
          final cmp = a.rate.compareTo(b.rate);
          if (cmp != 0) return cmp;
          return a.student.name
              .toLowerCase()
              .compareTo(b.student.name.toLowerCase());
        });

        final atRiskCount = studentStats
            .where((s) => s.totalSessions > 0 && s.rate < 75.0)
            .length;

        final selectedGroupLabel = activeGroupId == null
            ? 'All Groups'
            : (groupMap[activeGroupId]?.name ?? activeGroupId);
        final selectedSubjectLabel = activeSubjectId == null
            ? 'All Subjects'
            : (() {
          final sub = subjectMap[activeSubjectId];
          return sub == null
              ? activeSubjectId
              : '${sub.code} · ${sub.name}';
        })();

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            _FiltersCard(
              groups: filterGroups,
              subjects: filterSubjects,
              selectedGroupId: activeGroupId,
              selectedSubjectId: activeSubjectId,
              timeframe: _timeframe,
              onGroupChanged: (val) => setState(() {
                _selectedGroupId = val;
                _selectedSubjectId = null;
              }),
              onSubjectChanged: (val) =>
                  setState(() => _selectedSubjectId = val),
              onTimeframeChanged: (val) => setState(() => _timeframe = val),
            ),
            const SizedBox(height: 12),
            if (openCount > 0) ...[
              Card(
                color: colorScheme.secondaryContainer.withValues(alpha: 0.5),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 18,
                        color: colorScheme.onSecondaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '$openCount open session(s) excluded until closed.',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Row(
              children: [
                Expanded(
                  child: _KpiCard(
                    label: 'Overall Rate',
                    value: closedSessions.isEmpty
                        ? '--'
                        : '${overallRate.toStringAsFixed(1)}%',
                    color: overallRate >= 75
                        ? colorScheme.primary
                        : (overallRate >= 50
                        ? colorScheme.tertiary
                        : colorScheme.error),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _KpiCard(
                    label: 'Sessions',
                    value: '${closedSessions.length}',
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _KpiCard(
                    label: 'Below 75%',
                    value: '$atRiskCount',
                    color: atRiskCount > 0
                        ? colorScheme.error
                        : colorScheme.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Builder(
              builder: (btnCtx) => FilledButton.tonalIcon(
                onPressed: (_isExporting || closedSessions.isEmpty)
                    ? null
                    : () => _exportCsv(
                  buttonContext: btnCtx,
                  groupLabel: selectedGroupLabel,
                  subjectLabel: selectedSubjectLabel,
                  overallRate: overallRate,
                  studentStats: studentStats,
                  sessionStats: sessionStats,
                ),
                icon: _isExporting
                    ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
                    : const Icon(Icons.ios_share),
                label: Text(
                  _isExporting ? 'Preparing CSV...' : 'Export Report CSV',
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (closedSessions.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(
                        Icons.bar_chart_outlined,
                        size: 44,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'No closed sessions match these filters',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Close an attendance session or broaden your filters to view charts and rates.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              _SessionTrendChartCard(sessionStats: sessionStats),
              const SizedBox(height: 16),
              Text(
                'Student Breakdown (${studentStats.length})',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              if (studentStats.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'No enrolled students found for the selected group(s).',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                ...studentStats.map(
                      (stat) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _StudentStatTile(
                      stat: stat,
                      showGroupName: activeGroupId == null,
                    ),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

class _FiltersCard extends StatelessWidget {
  final List<GroupModel> groups;
  final List<SubjectModel> subjects;
  final String? selectedGroupId;
  final String? selectedSubjectId;
  final StatsTimeframe timeframe;
  final ValueChanged<String?> onGroupChanged;
  final ValueChanged<String?> onSubjectChanged;
  final ValueChanged<StatsTimeframe> onTimeframeChanged;

  const _FiltersCard({
    required this.groups,
    required this.subjects,
    required this.selectedGroupId,
    required this.selectedSubjectId,
    required this.timeframe,
    required this.onGroupChanged,
    required this.onSubjectChanged,
    required this.onTimeframeChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String?>(
              key: ValueKey('stats_group_$selectedGroupId'),
              initialValue: selectedGroupId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Group',
                prefixIcon: Icon(Icons.groups_outlined),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('All Groups'),
                ),
                ...groups.map(
                      (g) => DropdownMenuItem<String?>(
                    value: g.id,
                    child: Text(
                      g.isArchived ? '${g.name} (Archived)' : g.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: onGroupChanged,
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String?>(
              key: ValueKey('stats_sub_${selectedGroupId}_$selectedSubjectId'),
              initialValue: selectedSubjectId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Subject',
                prefixIcon: Icon(Icons.menu_book_outlined),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('All Subjects'),
                ),
                ...subjects.map(
                      (s) => DropdownMenuItem<String?>(
                    value: s.id,
                    child: Text(
                      s.isArchived
                          ? '${s.code} · ${s.name} (Archived)'
                          : '${s.code} · ${s.name}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: onSubjectChanged,
            ),
            const SizedBox(height: 10),
            SegmentedButton<StatsTimeframe>(
              segments: StatsTimeframe.values
                  .map(
                    (t) => ButtonSegment<StatsTimeframe>(
                  value: t,
                  label: Text(t.label),
                ),
              )
                  .toList(),
              selected: {timeframe},
              onSelectionChanged: (set) {
                if (set.isNotEmpty) onTimeframeChanged(set.first);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _KpiCard({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

class _SessionTrendChartCard extends StatelessWidget {
  final List<SessionAttendanceStat> sessionStats;

  const _SessionTrendChartCard({required this.sessionStats});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final recent = sessionStats.length > 10
        ? sessionStats.sublist(sessionStats.length - 10)
        : sessionStats;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 16, 18, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Attendance Trend (%)',
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  sessionStats.length > 10
                      ? 'Last 10 sessions'
                      : '${recent.length} session(s)',
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 210,
              child: BarChart(
                BarChartData(
                  maxY: 100,
                  minY: 0,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: 25,
                    getDrawingHorizontalLine: (value) => FlLine(
                      color: value == 75
                          ? colorScheme.primary.withValues(alpha: 0.35)
                          : colorScheme.outlineVariant.withValues(alpha: 0.45),
                      strokeWidth: value == 75 ? 1.5 : 1,
                      dashArray: value == 75 ? [5, 4] : null,
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  barTouchData: BarTouchData(
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipColor: (_) => colorScheme.inverseSurface,
                      getTooltipItem: (group, groupIndex, rod, rodIndex) {
                        final item = recent[group.x];
                        final dt = item.session.openedAt;
                        final dateStr =
                        dt == null ? '' : '${dt.month}/${dt.day} ';
                        return BarTooltipItem(
                          '$dateStr${item.subjectLabel}\n'
                              '${item.presentCount}/${item.expectedCount} '
                              '(${item.rate.toStringAsFixed(0)}%)',
                          TextStyle(
                            color: colorScheme.onInverseSurface,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        );
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    rightTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 38,
                        interval: 25,
                        getTitlesWidget: (value, meta) => SideTitleWidget(
                          meta: meta,
                          child: Text(
                            '${value.toInt()}%',
                            style: textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          if (idx < 0 || idx >= recent.length) {
                            return const SizedBox.shrink();
                          }
                          final dt = recent[idx].session.openedAt;
                          final label = dt == null
                              ? 'S${idx + 1}'
                              : '${dt.day}/${dt.month}';
                          return SideTitleWidget(
                            meta: meta,
                            space: 6,
                            child: Text(
                              label,
                              style: textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  barGroups: [
                    for (var i = 0; i < recent.length; i++)
                      BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: recent[i].rate.clamp(0.0, 100.0),
                            width: recent.length > 6 ? 16 : 24,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(6),
                            ),
                            color: recent[i].rate >= 75
                                ? colorScheme.primary
                                : (recent[i].rate >= 50
                                ? colorScheme.tertiary
                                : colorScheme.error),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StudentStatTile extends StatelessWidget {
  final StudentAttendanceStat stat;
  final bool showGroupName;

  const _StudentStatTile({
    required this.stat,
    required this.showGroupName,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final rate = stat.rate;

    final Color badgeBg;
    final Color badgeFg;
    if (rate >= 75) {
      badgeBg = colorScheme.primaryContainer;
      badgeFg = colorScheme.onPrimaryContainer;
    } else if (rate >= 50) {
      badgeBg = colorScheme.tertiaryContainer;
      badgeFg = colorScheme.onTertiaryContainer;
    } else {
      badgeBg = colorScheme.errorContainer;
      badgeFg = colorScheme.onErrorContainer;
    }

    final subtitleParts = <String>[
      if (stat.student.registrationNumber != null &&
          stat.student.registrationNumber!.isNotEmpty)
        stat.student.registrationNumber!,
      if (showGroupName) stat.groupName,
      '${stat.presentCount}/${stat.totalSessions} sessions',
    ];

    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: badgeBg,
          foregroundColor: badgeFg,
          child: Text(
            stat.student.name.isEmpty
                ? '?'
                : stat.student.name[0].toUpperCase(),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        title: Text(
          stat.student.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          subtitleParts.join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: badgeBg,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '${rate.toStringAsFixed(0)}%',
            style: textTheme.labelMedium?.copyWith(
              color: badgeFg,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}