import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../models/app_user.dart';
import '../../models/group_model.dart';
import '../../models/presence_model.dart';
import '../../models/session_model.dart';
import '../../models/subject_model.dart';

class StudentAttendanceStat {
  final AppUser student;
  final String groupName;
  final int presentCount;
  final int totalSessions;

  const StudentAttendanceStat({
    required this.student,
    required this.groupName,
    required this.presentCount,
    required this.totalSessions,
  });

  double get rate =>
      totalSessions > 0 ? (presentCount / totalSessions) * 100.0 : 0.0;
}

class SessionAttendanceStat {
  final SessionModel session;
  final String groupName;
  final String subjectLabel;
  final int presentCount;
  final int expectedCount;

  const SessionAttendanceStat({
    required this.session,
    required this.groupName,
    required this.subjectLabel,
    required this.presentCount,
    required this.expectedCount,
  });

  double get rate =>
      expectedCount > 0 ? (presentCount / expectedCount) * 100.0 : 0.0;
}

class CsvExportService {
  const CsvExportService._();

  static Future<void> exportGroupSummaryCsv({
    required Rect? shareOrigin,
    required String groupLabel,
    required String subjectLabel,
    required String timeframeLabel,
    required double overallRate,
    required List<StudentAttendanceStat> studentStats,
    required List<SessionAttendanceStat> sessionStats,
  }) async {
    final buffer = StringBuffer();

    buffer.writeln(_row(['QR-Attend Attendance Report']));
    buffer.writeln(_row(['Group', groupLabel]));
    buffer.writeln(_row(['Subject', subjectLabel]));
    buffer.writeln(_row(['Timeframe', timeframeLabel]));
    buffer.writeln(_row(['Closed Sessions', '${sessionStats.length}']));
    buffer.writeln(
      _row(['Overall Attendance Rate', '${overallRate.toStringAsFixed(1)}%']),
    );
    buffer.writeln(
      _row(['Exported At', _formatDateTime(DateTime.now())]),
    );
    buffer.writeln();

    buffer.writeln(_row(['Student Summary']));
    buffer.writeln(
      _row([
        'Student Name',
        'Registration Number',
        'Group',
        'Present',
        'Total Sessions',
        'Attendance Rate (%)',
      ]),
    );
    for (final st in studentStats) {
      buffer.writeln(
        _row([
          st.student.name,
          st.student.registrationNumber ?? '',
          st.groupName,
          '${st.presentCount}',
          '${st.totalSessions}',
          st.rate.toStringAsFixed(1),
        ]),
      );
    }

    buffer.writeln();
    buffer.writeln(_row(['Session Breakdown']));
    buffer.writeln(
      _row([
        'Opened At',
        'Group',
        'Subject',
        'Room',
        'Present',
        'Expected',
        'Rate (%)',
      ]),
    );
    for (final ss in sessionStats) {
      buffer.writeln(
        _row([
          _formatDateTime(ss.session.openedAt),
          ss.groupName,
          ss.subjectLabel,
          ss.session.room,
          '${ss.presentCount}',
          '${ss.expectedCount}',
          ss.rate.toStringAsFixed(1),
        ]),
      );
    }

    final safeGroup = _slug(groupLabel);
    final stamp = _fileTimestamp(DateTime.now());
    await _writeAndShare(
      filename: 'attendance_${safeGroup}_$stamp.csv',
      csvContent: buffer.toString(),
      subject: 'QR-Attend Report — $groupLabel',
      shareOrigin: shareOrigin,
    );
  }

  static Future<void> exportSessionCsv({
    required Rect? shareOrigin,
    required SessionModel session,
    required GroupModel? group,
    required SubjectModel? subject,
    required List<AppUser> students,
    required List<PresenceModel> presences,
  }) async {
    final groupLabel = group?.name ?? session.groupId;
    final subjectLabel = subject == null
        ? session.subjectId
        : '${subject.code} · ${subject.name}';

    final presenceMap = {for (final p in presences) p.studentId: p};
    final knownStudentIds = {for (final s in students) s.uid};

    // Include enrolled roster + any extra presence docs whose profile was removed.
    final allRows = <({
    String name,
    String reg,
    String status,
    String distance,
    String reason,
    String checkedInAt,
    })>[];

    for (final student in students) {
      final p = presenceMap[student.uid];
      allRows.add((
      name: student.name,
      reg: student.registrationNumber ?? '',
      status: p == null
          ? 'Absent'
          : (p.isManual ? 'Present (Manual)' : 'Present (QR)'),
      distance: p != null && !p.isManual && p.distance != null
          ? '${p.distance!.round()}'
          : '',
      reason: p?.reason ?? '',
      checkedInAt: p == null ? '' : _formatDateTime(p.createdAt),
      ));
    }

    for (final p in presences) {
      if (!knownStudentIds.contains(p.studentId)) {
        allRows.add((
        name: p.studentId,
        reg: '',
        status: p.isManual ? 'Present (Manual)' : 'Present (QR)',
        distance: !p.isManual && p.distance != null
            ? '${p.distance!.round()}'
            : '',
        reason: p.reason ?? '',
        checkedInAt: _formatDateTime(p.createdAt),
        ));
      }
    }

    final buffer = StringBuffer();
    buffer.writeln(_row(['QR-Attend Session Roster']));
    buffer.writeln(_row(['Group', groupLabel]));
    buffer.writeln(_row(['Subject', subjectLabel]));
    buffer.writeln(_row(['Room', session.room]));
    buffer.writeln(_row(['Status', session.isOpen ? 'OPEN' : 'CLOSED']));
    buffer.writeln(_row(['Opened At', _formatDateTime(session.openedAt)]));
    buffer.writeln();
    buffer.writeln(
      _row([
        'Student Name',
        'Registration Number',
        'Attendance Status',
        'Distance (m)',
        'Reason',
        'Checked-In At',
      ]),
    );
    for (final r in allRows) {
      buffer.writeln(
        _row([
          r.name,
          r.reg,
          r.status,
          r.distance,
          r.reason,
          r.checkedInAt,
        ]),
      );
    }

    final stamp = _fileTimestamp(session.openedAt ?? DateTime.now());
    await _writeAndShare(
      filename: 'session_${_slug(groupLabel)}_$stamp.csv',
      csvContent: buffer.toString(),
      subject: 'QR-Attend Session — $groupLabel ($subjectLabel)',
      shareOrigin: shareOrigin,
    );
  }

  static Future<void> _writeAndShare({
    required String filename,
    required String csvContent,
    required String subject,
    required Rect? shareOrigin,
  }) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$filename');
    await file.writeAsString(csvContent, flush: true);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'text/csv')],
        subject: subject,
        title: subject,
        sharePositionOrigin: shareOrigin,
      ),
    );
  }

  static String _row(List<String> cells) => cells.map(_escapeCsv).join(',');

  static String _escapeCsv(String value) {
    var sanitized = value;
    if (sanitized.isNotEmpty && '=+-@\t\r'.contains(sanitized[0])) {
      sanitized = "'$sanitized";
    }
    final escaped = sanitized.replaceAll('"', '""');
    return '"$escaped"';
  }

  static String _slug(String input) {
    final cleaned = input
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return cleaned.isEmpty ? 'report' : cleaned;
  }

  static String _formatDateTime(DateTime? dt) {
    if (dt == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  static String _fileTimestamp(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}${two(dt.month)}${two(dt.day)}_${two(dt.hour)}${two(dt.minute)}';
  }
}