import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/app_user.dart';
import '../../models/group_model.dart';
import '../../models/presence_model.dart';
import '../../models/subject_model.dart';
import '../academics/academics_provider.dart';
import '../sessions/session_provider.dart';
import 'ai_summary_service.dart';
import 'csv_export_service.dart';
import 'stats_tab.dart';

class AiSummaryTab extends ConsumerStatefulWidget {
  const AiSummaryTab({super.key});

  @override
  ConsumerState<AiSummaryTab> createState() => _AiSummaryTabState();
}

class _AiSummaryTabState extends ConsumerState<AiSummaryTab> {
  String? _selectedGroupId;
  String? _selectedSubjectId;
  StatsTimeframe _timeframe = StatsTimeframe.all;

  bool _isGenerating = false;
  String? _errorMessage;
  AiAttendanceSummary? _summary;
  String _lastGroupLabel = 'All Groups';
  String _lastSubjectLabel = 'All Subjects';
  String _lastTimeframeLabel = 'All';

  Future<void> _generate({
    required String groupLabel,
    required String subjectLabel,
    required double overallRate,
    required List<StudentAttendanceStat> studentStats,
    required List<SessionAttendanceStat> sessionStats,
  }) async {
    setState(() {
      _isGenerating = true;
      _errorMessage = null;
    });

    try {
      final result = await AiSummaryService.generateSummary(
        groupLabel: groupLabel,
        subjectLabel: subjectLabel,
        timeframeLabel: _timeframe.label,
        overallRate: overallRate,
        studentStats: studentStats,
        sessionStats: sessionStats,
      );
      if (!mounted) return;
      setState(() {
        _isGenerating = false;
        _summary = result;
        _lastGroupLabel = groupLabel;
        _lastSubjectLabel = subjectLabel;
        _lastTimeframeLabel = _timeframe.label;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isGenerating = false;
        _errorMessage = e.toString();
      });
    }
  }

  Future<void> _copySummary() async {
    final summary = _summary;
    if (summary == null) return;
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(
      ClipboardData(
        text: summary.toPlainText(
          groupLabel: _lastGroupLabel,
          subjectLabel: _lastSubjectLabel,
          timeframeLabel: _lastTimeframeLabel,
        ),
      ),
    );
    messenger.showSnackBar(
      const SnackBar(content: Text('AI summary copied to clipboard.')),
    );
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
            'Could not load sessions for AI summary: $err',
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

        final closedSessions = groupScopedSessions.where((s) {
          if (s.isOpen) return false;
          if (activeSubjectId != null && s.subjectId != activeSubjectId) {
            return false;
          }
          if (cutoff != null) {
            final dt = s.openedAt;
            if (dt == null || dt.isBefore(cutoff)) return false;
          }
          return true;
        }).toList()
          ..sort((a, b) {
            final aTime = a.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
            final bTime = b.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
            return aTime.compareTo(bTime);
          });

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

        var totalPresentSlots = 0;
        var totalExpectedSlots = 0;
        final sessionStats = <SessionAttendanceStat>[];

        for (final s in closedSessions) {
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
              groupName: grp?.name ?? s.groupId,
              subjectLabel: sub == null
                  ? s.subjectId
                  : '${sub.code} · ${sub.name}',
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
          closedSessions.where((s) => s.groupId == gid).toList();
          final grpName = groupMap[gid]?.name ?? gid;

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

        final groupLabel = activeGroupId == null
            ? 'All Groups'
            : (groupMap[activeGroupId]?.name ?? activeGroupId);
        final subjectLabel = activeSubjectId == null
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
            Card(
              color: colorScheme.secondaryContainer.withValues(alpha: 0.45),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(
                      Icons.verified_user_outlined,
                      size: 20,
                      color: colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Privacy-first AI: student names, emails, and IDs are replaced with S-01..S-N codes before calling Gemini.',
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
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<String?>(
                      key: ValueKey('ai_group_$activeGroupId'),
                      initialValue: activeGroupId,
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
                        ...filterGroups.map(
                              (g) => DropdownMenuItem<String?>(
                            value: g.id,
                            child: Text(
                              g.isArchived ? '${g.name} (Archived)' : g.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      onChanged: _isGenerating
                          ? null
                          : (val) => setState(() {
                        _selectedGroupId = val;
                        _selectedSubjectId = null;
                      }),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      key: ValueKey('ai_sub_${activeGroupId}_$activeSubjectId'),
                      initialValue: activeSubjectId,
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
                        ...filterSubjects.map(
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
                      onChanged: _isGenerating
                          ? null
                          : (val) => setState(() => _selectedSubjectId = val),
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
                      selected: {_timeframe},
                      onSelectionChanged: _isGenerating
                          ? null
                          : (set) {
                        if (set.isNotEmpty) {
                          setState(() => _timeframe = set.first);
                        }
                      },
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: (_isGenerating || closedSessions.isEmpty)
                          ? null
                          : () => _generate(
                        groupLabel: groupLabel,
                        subjectLabel: subjectLabel,
                        overallRate: overallRate,
                        studentStats: studentStats,
                        sessionStats: sessionStats,
                      ),
                      icon: _isGenerating
                          ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                          : const Icon(Icons.auto_awesome),
                      label: Text(
                        _isGenerating
                            ? 'Analyzing ${closedSessions.length} session(s)...'
                            : 'Generate AI Summary (${closedSessions.length} sessions)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (closedSessions.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'Close at least one session matching these filters to generate an AI attendance summary.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            if (_errorMessage != null) ...[
              Card(
                color: colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _errorMessage!,
                        style: TextStyle(color: colorScheme.onErrorContainer),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: (_isGenerating || closedSessions.isEmpty)
                            ? null
                            : () => _generate(
                          groupLabel: groupLabel,
                          subjectLabel: subjectLabel,
                          overallRate: overallRate,
                          studentStats: studentStats,
                          sessionStats: sessionStats,
                        ),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_summary != null) ...[
              _SummaryHeaderCard(
                summary: _summary!,
                scopeLabel:
                '$_lastGroupLabel · $_lastSubjectLabel · $_lastTimeframeLabel',
                onCopy: _copySummary,
              ),
              const SizedBox(height: 12),
              if (_summary!.observations.isNotEmpty) ...[
                _BulletSectionCard(
                  title: 'Key Observations',
                  icon: Icons.insights_outlined,
                  items: _summary!.observations,
                ),
                const SizedBox(height: 12),
              ],
              _AtRiskSectionCard(students: _summary!.atRiskStudents),
              const SizedBox(height: 12),
              if (_summary!.recommendedActions.isNotEmpty)
                _BulletSectionCard(
                  title: 'Recommended Actions',
                  icon: Icons.checklist_outlined,
                  items: _summary!.recommendedActions,
                  numbered: true,
                ),
            ],
          ],
        );
      },
    );
  }
}

class _SummaryHeaderCard extends StatelessWidget {
  final AiAttendanceSummary summary;
  final String scopeLabel;
  final VoidCallback onCopy;

  const _SummaryHeaderCard({
    required this.summary,
    required this.scopeLabel,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final (Color bg, Color fg, IconData icon) = switch (summary.trend) {
      AttendanceTrend.hausse => (
      colorScheme.primaryContainer,
      colorScheme.onPrimaryContainer,
      Icons.trending_up,
      ),
      AttendanceTrend.stable => (
      colorScheme.secondaryContainer,
      colorScheme.onSecondaryContainer,
      Icons.trending_flat,
      ),
      AttendanceTrend.baisse => (
      colorScheme.errorContainer,
      colorScheme.onErrorContainer,
      Icons.trending_down,
      ),
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 16, color: fg),
                      const SizedBox(width: 6),
                      Text(
                        summary.trend.label,
                        style: textTheme.labelMedium?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Copy summary',
                  onPressed: onCopy,
                  icon: const Icon(Icons.copy_outlined),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              scopeLabel,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              summary.summary,
              style: textTheme.bodyLarge,
            ),
          ],
        ),
      ),
    );
  }
}

class _BulletSectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<String> items;
  final bool numbered;

  const _BulletSectionCard({
    required this.title,
    required this.icon,
    required this.items,
    this.numbered = false,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < items.length; i++) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      numbered ? '${i + 1}. ' : '• ',
                      style: textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: colorScheme.primary,
                      ),
                    ),
                    Expanded(
                      child: Text(items[i], style: textTheme.bodyMedium),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AtRiskSectionCard extends StatelessWidget {
  final List<HydratedAtRiskStudent> students;

  const _AtRiskSectionCard({required this.students});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  students.isEmpty
                      ? Icons.check_circle_outline
                      : Icons.warning_amber_outlined,
                  size: 20,
                  color: students.isEmpty
                      ? colorScheme.primary
                      : colorScheme.error,
                ),
                const SizedBox(width: 8),
                Text(
                  'At-Risk Students (${students.length})',
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (students.isEmpty)
              Text(
                'No students flagged at risk for this selection.',
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final item in students) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${item.stat.rate.toStringAsFixed(0)}%',
                          style: textTheme.labelMedium?.copyWith(
                            color: colorScheme.onErrorContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${item.stat.student.name} '
                                  '(${item.stat.presentCount}/${item.stat.totalSessions})',
                              style: textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.reason,
                              style: textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
          ],
        ),
      ),
    );
  }
}