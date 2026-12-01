import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/presence_model.dart';
import '../../models/session_model.dart';
import '../../models/subject_model.dart';
import 'student_checkin_provider.dart';

class StudentHistoryTab extends ConsumerStatefulWidget {
  const StudentHistoryTab({super.key});

  @override
  ConsumerState<StudentHistoryTab> createState() => _StudentHistoryTabState();
}

class _StudentHistoryTabState extends ConsumerState<StudentHistoryTab> {
  String? _selectedSubjectId;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final sessionsAsync = ref.watch(studentGroupSessionsProvider);
    final subjects =
        ref.watch(allSubjectsProvider).value ?? const <SubjectModel>[];
    final subjectMap = {for (final s in subjects) s.id: s};

    return sessionsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Could not load attendance history: $err',
            textAlign: TextAlign.center,
            style: TextStyle(color: colorScheme.error),
          ),
        ),
      ),
      data: (allSessions) {
        if (allSessions.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.history_toggle_off,
                    size: 52,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'No attendance history yet',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Your group sessions and check-in records will appear here.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        final subjectIdsInSessions = {
          for (final s in allSessions) s.subjectId,
        }.toList()
          ..sort((a, b) {
            final aLabel = subjectMap[a]?.code ?? a;
            final bLabel = subjectMap[b]?.code ?? b;
            return aLabel.compareTo(bLabel);
          });

        final activeSubjectFilter =
        subjectIdsInSessions.contains(_selectedSubjectId)
            ? _selectedSubjectId
            : null;

        final filteredSessions = activeSubjectFilter == null
            ? allSessions
            : allSessions
            .where((s) => s.subjectId == activeSubjectFilter)
            .toList();

        var presentCount = 0;
        var missedCount = 0;
        var qrCount = 0;
        var manualCount = 0;
        var openPendingCount = 0;

        final presenceBySession = <String, PresenceModel?>{};
        for (final session in filteredSessions) {
          final presence =
              ref.watch(mySessionPresenceProvider(session.id)).value;
          presenceBySession[session.id] = presence;
          if (presence != null) {
            presentCount++;
            if (presence.isManual) {
              manualCount++;
            } else {
              qrCount++;
            }
          } else if (session.isOpen) {
            openPendingCount++;
          } else {
            missedCount++;
          }
        }

        final countedTotal = presentCount + missedCount;
        final rate =
        countedTotal > 0 ? (presentCount / countedTotal) * 100.0 : 0.0;

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            _HistorySummaryCard(
              rate: rate,
              presentCount: presentCount,
              missedCount: missedCount,
              qrCount: qrCount,
              manualCount: manualCount,
              openPendingCount: openPendingCount,
              hasData: countedTotal > 0,
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String?>(
              key: ValueKey('student_hist_sub_$activeSubjectFilter'),
              initialValue: activeSubjectFilter,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Filter by Subject',
                prefixIcon: Icon(Icons.menu_book_outlined),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('All Subjects'),
                ),
                ...subjectIdsInSessions.map((id) {
                  final sub = subjectMap[id];
                  final label = sub == null
                      ? id
                      : sub.isArchived
                      ? '${sub.code} · ${sub.name} (Archived)'
                      : '${sub.code} · ${sub.name}';
                  return DropdownMenuItem<String?>(
                    value: id,
                    child: Text(label, overflow: TextOverflow.ellipsis),
                  );
                }),
              ],
              onChanged: (val) => setState(() => _selectedSubjectId = val),
            ),
            const SizedBox(height: 16),
            Text(
              'Sessions (${filteredSessions.length})',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            ...filteredSessions.map(
                  (session) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _HistorySessionTile(
                  session: session,
                  subject: subjectMap[session.subjectId],
                  presence: presenceBySession[session.id],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _HistorySummaryCard extends StatelessWidget {
  final double rate;
  final int presentCount;
  final int missedCount;
  final int qrCount;
  final int manualCount;
  final int openPendingCount;
  final bool hasData;

  const _HistorySummaryCard({
    required this.rate,
    required this.presentCount,
    required this.missedCount,
    required this.qrCount,
    required this.manualCount,
    required this.openPendingCount,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final Color rateColor;
    if (!hasData) {
      rateColor = colorScheme.onSurfaceVariant;
    } else if (rate >= 75) {
      rateColor = colorScheme.primary;
    } else if (rate >= 50) {
      rateColor = colorScheme.tertiary;
    } else {
      rateColor = colorScheme.error;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  hasData ? '${rate.toStringAsFixed(1)}%' : '--',
                  style: textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: rateColor,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Overall Attendance Rate',
                    style: textTheme.titleSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: hasData ? (rate / 100.0).clamp(0.0, 1.0) : 0.0,
                minHeight: 8,
                color: rateColor,
                backgroundColor: colorScheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _MiniStat(
                    label: 'Present',
                    value: '$presentCount',
                    color: colorScheme.primary,
                  ),
                ),
                Expanded(
                  child: _MiniStat(
                    label: 'Missed',
                    value: '$missedCount',
                    color: colorScheme.error,
                  ),
                ),
                Expanded(
                  child: _MiniStat(
                    label: 'QR / Manual',
                    value: '$qrCount / $manualCount',
                    color: colorScheme.onSurface,
                  ),
                ),
              ],
            ),
            if (openPendingCount > 0) ...[
              const SizedBox(height: 10),
              Text(
                '$openPendingCount open session(s) currently awaiting check-in.',
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MiniStat({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        Text(
          label,
          style: textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _HistorySessionTile extends StatelessWidget {
  final SessionModel session;
  final SubjectModel? subject;
  final PresenceModel? presence;

  const _HistorySessionTile({
    required this.session,
    required this.subject,
    required this.presence,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final subjectTitle = subject == null
        ? session.subjectId
        : subject!.isArchived
        ? '${subject!.code} · ${subject!.name} (Archived)'
        : '${subject!.code} · ${subject!.name}';

    final bool isPresent = presence != null;
    final bool isOpenPending = !isPresent && session.isOpen;

    final Color badgeBg;
    final Color badgeFg;
    final String badgeLabel;
    final IconData icon;

    if (isPresent && presence!.isManual) {
      badgeBg = colorScheme.secondaryContainer;
      badgeFg = colorScheme.onSecondaryContainer;
      badgeLabel = 'Manual';
      icon = Icons.edit_note;
    } else if (isPresent) {
      badgeBg = colorScheme.primaryContainer;
      badgeFg = colorScheme.onPrimaryContainer;
      badgeLabel = 'Present';
      icon = Icons.check_circle_outline;
    } else if (isOpenPending) {
      badgeBg = colorScheme.tertiaryContainer;
      badgeFg = colorScheme.onTertiaryContainer;
      badgeLabel = 'Open';
      icon = Icons.qr_code_scanner;
    } else {
      badgeBg = colorScheme.errorContainer;
      badgeFg = colorScheme.onErrorContainer;
      badgeLabel = 'Missed';
      icon = Icons.cancel_outlined;
    }

    final detailParts = <String>[
      'Room ${session.room}',
      _formatDateTime(session.openedAt),
      if (isPresent && !presence!.isManual && presence!.distance != null)
        '${presence!.distance!.round()} m',
      if (isPresent &&
          presence!.isManual &&
          presence!.reason != null &&
          presence!.reason!.isNotEmpty)
        presence!.reason!,
    ];

    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: badgeBg,
          foregroundColor: badgeFg,
          child: Icon(icon),
        ),
        title: Text(
          subjectTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          detailParts.join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: isOpenPending
            ? TextButton(
          onPressed: () => context.push('/student/scan'),
          child: const Text('Scan'),
        )
            : Container(
          padding:
          const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: badgeBg,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            badgeLabel,
            style: textTheme.labelSmall?.copyWith(
              color: badgeFg,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  String _formatDateTime(DateTime? dt) {
    if (dt == null) return 'Unknown date';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }
}