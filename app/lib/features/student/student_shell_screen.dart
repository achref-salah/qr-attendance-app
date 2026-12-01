import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/app_user.dart';
import '../../models/group_model.dart';
import '../../models/session_model.dart';
import '../../models/subject_model.dart';
import '../auth/auth_provider.dart';
import 'student_checkin_provider.dart';
import 'student_history_tab.dart';

class StudentShellScreen extends ConsumerStatefulWidget {
  const StudentShellScreen({super.key});

  @override
  ConsumerState<StudentShellScreen> createState() => _StudentShellScreenState();
}

class _StudentShellScreenState extends ConsumerState<StudentShellScreen> {
  int _selectedIndex = 0;

  static const _titles = [
    'Check-In',
    'Attendance History',
    'Profile',
  ];

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProfileProvider).value;
    final group = ref.watch(studentGroupProvider).value;
    final groupLabel = group == null
        ? (user?.groupId ?? '-')
        : (group.isArchived ? '${group.name} (Archived)' : group.name);

    return Scaffold(
      appBar: AppBar(
        title: Text(_titles[_selectedIndex]),
        actions: [
          IconButton(
            tooltip: 'Log out',
            onPressed: () => ref.read(authRepositoryProvider).signOut(),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: switch (_selectedIndex) {
        0 => _StudentCheckInTab(user: user, groupLabel: groupLabel),
        1 => const StudentHistoryTab(),
        _ => _StudentProfileTab(
          user: user,
          group: group,
          groupLabel: groupLabel,
          onSignOut: () => ref.read(authRepositoryProvider).signOut(),
        ),
      },
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) => setState(() => _selectedIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.qr_code_scanner_outlined),
            selectedIcon: Icon(Icons.qr_code_scanner),
            label: 'Check-In',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
            label: 'History',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}

class _StudentCheckInTab extends ConsumerWidget {
  final AppUser? user;
  final String groupLabel;

  const _StudentCheckInTab({
    required this.user,
    required this.groupLabel,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final openSessionsAsync = ref.watch(studentOpenSessionsProvider);
    final subjects =
        ref.watch(allSubjectsProvider).value ?? const <SubjectModel>[];
    final subjectMap = {for (final s in subjects) s.id: s};

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: colorScheme.primaryContainer,
                  foregroundColor: colorScheme.onPrimaryContainer,
                  child: const Icon(Icons.person),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        user?.name ?? 'Student',
                        style: textTheme.titleMedium,
                      ),
                      Text(
                        'Reg. No: ${user?.registrationNumber ?? '-'}  |  $groupLabel',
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
        ),
        const SizedBox(height: 20),
        Text(
          'Active Session',
          style: textTheme.titleSmall?.copyWith(
            color: colorScheme.primary,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        openSessionsAsync.when(
          loading: () => const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
          error: (err, _) => Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Could not load active sessions: $err',
                style: TextStyle(color: colorScheme.error),
              ),
            ),
          ),
          data: (openSessions) {
            if (openSessions.isEmpty) {
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.event_busy_outlined,
                        size: 40,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'No open session for $groupLabel right now',
                        textAlign: TextAlign.center,
                        style: textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'When your teacher starts attendance, it will appear here automatically.',
                        textAlign: TextAlign.center,
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        onPressed: () => context.push('/student/scan'),
                        icon: const Icon(Icons.qr_code_scanner),
                        label: const Text('Scan QR Code Anyway'),
                      ),
                    ],
                  ),
                ),
              );
            }

            return Column(
              children: openSessions
                  .map(
                    (session) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _OpenSessionBannerCard(
                    session: session,
                    subject: subjectMap[session.subjectId],
                  ),
                ),
              )
                  .toList(),
            );
          },
        ),
      ],
    );
  }
}

class _OpenSessionBannerCard extends ConsumerWidget {
  final SessionModel session;
  final SubjectModel? subject;

  const _OpenSessionBannerCard({
    required this.session,
    required this.subject,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final presenceAsync = ref.watch(mySessionPresenceProvider(session.id));
    final presence = presenceAsync.value;
    final isCheckedIn = presence != null;

    final subjectLabel = subject == null
        ? session.subjectId
        : '${subject!.code} · ${subject!.name}';

    return Card(
      color: isCheckedIn
          ? colorScheme.primaryContainer.withValues(alpha: 0.45)
          : colorScheme.secondaryContainer.withValues(alpha: 0.55),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isCheckedIn
                        ? colorScheme.primary
                        : colorScheme.secondary,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    isCheckedIn ? 'CHECKED IN ✓' : 'OPEN',
                    style: textTheme.labelSmall?.copyWith(
                      color: isCheckedIn
                          ? colorScheme.onPrimary
                          : colorScheme.onSecondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Room ${session.room}',
                    textAlign: TextAlign.end,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              subjectLabel,
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            if (isCheckedIn) ...[
              Text(
                presence.isManual
                    ? 'Marked present manually by your teacher.'
                    : 'Checked in via QR (${presence.distance?.round() ?? 0} m away).',
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ] else ...[
              Text(
                'Scan the classroom QR code within 100 m to record your attendance.',
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => context.push('/student/scan'),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan QR Code'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StudentProfileTab extends StatelessWidget {
  final AppUser? user;
  final GroupModel? group;
  final String groupLabel;
  final VoidCallback onSignOut;

  const _StudentProfileTab({
    required this.user,
    required this.group,
    required this.groupLabel,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 26,
                      backgroundColor: colorScheme.primaryContainer,
                      foregroundColor: colorScheme.onPrimaryContainer,
                      child: const Icon(Icons.school_outlined, size: 28),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            user?.name ?? 'Student',
                            style: textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Student Account',
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const Divider(height: 28),
                _ProfileInfoRow(
                  icon: Icons.badge_outlined,
                  label: 'Registration Number',
                  value: user?.registrationNumber ?? '-',
                ),
                const SizedBox(height: 12),
                _ProfileInfoRow(
                  icon: Icons.groups_outlined,
                  label: 'Group',
                  value: groupLabel,
                ),
                if (group != null) ...[
                  const SizedBox(height: 12),
                  _ProfileInfoRow(
                    icon: Icons.menu_book_outlined,
                    label: 'Linked Subjects',
                    value: '${group!.subjectIds.length}',
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            foregroundColor: colorScheme.error,
          ),
          onPressed: onSignOut,
          icon: const Icon(Icons.logout),
          label: const Text('Log Out'),
        ),
      ],
    );
  }
}

class _ProfileInfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _ProfileInfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        Icon(icon, size: 20, color: colorScheme.onSurfaceVariant),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Text(
          value,
          style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}