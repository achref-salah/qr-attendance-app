import 'dart:convert';
import 'package:firebase_ai/firebase_ai.dart';
import 'csv_export_service.dart';

enum AttendanceTrend {
  hausse('hausse', 'Improving'),
  stable('stable', 'Stable'),
  baisse('baisse', 'Declining');

  final String rawValue;
  final String label;

  const AttendanceTrend(this.rawValue, this.label);

  static AttendanceTrend? fromRaw(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'hausse' => AttendanceTrend.hausse,
      'stable' => AttendanceTrend.stable,
      'baisse' => AttendanceTrend.baisse,
      _ => null,
    };
  }
}

class HydratedAtRiskStudent {
  final String code;
  final StudentAttendanceStat stat;
  final String reason;

  const HydratedAtRiskStudent({
    required this.code,
    required this.stat,
    required this.reason,
  });
}

class AiAttendanceSummary {
  final AttendanceTrend trend;
  final String summary;
  final List<String> observations;
  final List<HydratedAtRiskStudent> atRiskStudents;
  final List<String> recommendedActions;
  final int anonymizedStudentCount;
  final DateTime generatedAt;

  const AiAttendanceSummary({
    required this.trend,
    required this.summary,
    required this.observations,
    required this.atRiskStudents,
    required this.recommendedActions,
    required this.anonymizedStudentCount,
    required this.generatedAt,
  });

  String toPlainText({
    required String groupLabel,
    required String subjectLabel,
    required String timeframeLabel,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('QR-Attend AI Summary ($groupLabel | $subjectLabel | $timeframeLabel)');
    buffer.writeln('Trend: ${trend.label} (${trend.rawValue})');
    buffer.writeln();
    buffer.writeln('Executive Summary:');
    buffer.writeln(summary);
    if (observations.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('Key Observations:');
      for (final item in observations) {
        buffer.writeln('- $item');
      }
    }
    if (atRiskStudents.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('At-Risk Students:');
      for (final item in atRiskStudents) {
        buffer.writeln(
          '- ${item.stat.student.name} '
              '(${item.stat.presentCount}/${item.stat.totalSessions}, '
              '${item.stat.rate.toStringAsFixed(0)}%): ${item.reason}',
        );
      }
    }
    if (recommendedActions.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('Recommended Actions:');
      for (var i = 0; i < recommendedActions.length; i++) {
        buffer.writeln('${i + 1}. ${recommendedActions[i]}');
      }
    }
    return buffer.toString().trim();
  }
}

class AiSummaryException implements Exception {
  final String message;
  const AiSummaryException(this.message);

  @override
  String toString() => message;
}

class AiSummaryService {
  const AiSummaryService._();

  static final RegExp _codePattern = RegExp(r'\bS-\d{2,}\b');

  static Future<AiAttendanceSummary> generateSummary({
    required String groupLabel,
    required String subjectLabel,
    required String timeframeLabel,
    required double overallRate,
    required List<StudentAttendanceStat> studentStats,
    required List<SessionAttendanceStat> sessionStats,
  }) async {
    if (sessionStats.isEmpty) {
      throw const AiSummaryException(
        'At least one closed session is required to generate an AI summary.',
      );
    }

    // Deterministic pseudonymization: S-01..S-N with zero student PII.
    final sortedStudents = [...studentStats]..sort(
          (a, b) => a.student.uid.compareTo(b.student.uid),
    );

    final codeToStat = <String, StudentAttendanceStat>{};
    final anonymizedStudents = <Map<String, dynamic>>[];

    for (var i = 0; i < sortedStudents.length; i++) {
      final code = 'S-${(i + 1).toString().padLeft(2, '0')}';
      final st = sortedStudents[i];
      codeToStat[code] = st;
      anonymizedStudents.add({
        'code': code,
        'presentCount': st.presentCount,
        'totalSessions': st.totalSessions,
        'ratePercent': double.parse(st.rate.toStringAsFixed(1)),
      });
    }

    final anonymizedSessions = <Map<String, dynamic>>[
      for (var i = 0; i < sessionStats.length; i++)
        {
          'sessionNumber': i + 1,
          'date': _formatDate(sessionStats[i].session.openedAt),
          'subject': sessionStats[i].subjectLabel,
          'presentCount': sessionStats[i].presentCount,
          'expectedCount': sessionStats[i].expectedCount,
          'ratePercent': double.parse(
            sessionStats[i].rate.toStringAsFixed(1),
          ),
        },
    ];

    final payload = {
      'context': {
        'group': groupLabel,
        'subject': subjectLabel,
        'timeframe': timeframeLabel,
        'closedSessions': sessionStats.length,
        'overallRatePercent': double.parse(overallRate.toStringAsFixed(1)),
      },
      'sessionsChronological': anonymizedSessions,
      'students': anonymizedStudents,
    };

    final schema = Schema.object(
      properties: {
        'trend': Schema.enumString(
          enumValues: const ['hausse', 'stable', 'baisse'],
          description:
          'Overall attendance trajectory across sessions: hausse (improving), stable, or baisse (declining).',
        ),
        'summary': Schema.string(
          description:
          'Concise 2-3 sentence executive summary in English referencing only S-xx codes for students.',
        ),
        'observations': Schema.array(
          items: Schema.string(
            description: 'Concrete data-backed observation in English.',
          ),
          description: '2 to 4 key attendance observations.',
        ),
        'atRiskStudents': Schema.array(
          items: Schema.object(
            properties: {
              'code': Schema.string(
                description:
                'Exact student pseudonym code from input (e.g. S-01).',
              ),
              'reason': Schema.string(
                description: 'Brief attendance concern in English.',
              ),
            },
          ),
          description:
          'Students whose attendance is below 75% or declining sharply. Empty array if none.',
        ),
        'recommendedActions': Schema.array(
          items: Schema.string(
            description: 'Actionable teacher recommendation in English.',
          ),
          description: '2 to 4 practical recommendations for the teacher.',
        ),
      },
    );

    final prompt = '''
You are an academic attendance analyst for a university instructor.
Analyze the following anonymized attendance dataset and return JSON matching the schema.

Rules:
1. Write all narrative text in clear, concise English.
2. NEVER invent student names, registration numbers, or codes. Only cite student codes that appear in "students" (e.g. S-01).
3. Base "trend" strictly on the chronological progression of sessionsChronological:
   - "hausse" if attendance is improving over recent sessions
   - "baisse" if attendance is declining over recent sessions
   - "stable" if flat or only 1 session exists
4. Only include students in "atRiskStudents" whose ratePercent is under 75 or shows concerning absence.

Dataset:
${jsonEncode(payload)}
''';

    late final GenerateContentResponse response;
    try {
      final model = FirebaseAI.googleAI().generativeModel(
        model: 'gemini-3.5-flash-lite',
        generationConfig: GenerationConfig(
          temperature: 0.2,
          responseMimeType: 'application/json',
          responseSchema: schema,
        ),
      );
      response = await model.generateContent([Content.text(prompt)]);
    } catch (e) {
      throw AiSummaryException(_mapAiError(e));
    }

    final rawText = response.text?.trim() ?? '';
    if (rawText.isEmpty) {
      throw const AiSummaryException(
        'Gemini returned an empty response. Please try again.',
      );
    }

    late final Map<String, dynamic> parsed;
    try {
      final decoded = jsonDecode(rawText);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Expected JSON object');
      }
      parsed = decoded;
    } catch (_) {
      throw const AiSummaryException(
        'Received an invalid structured response from AI. Please retry.',
      );
    }

    final trend = AttendanceTrend.fromRaw(parsed['trend'] as String?);
    if (trend == null) {
      throw const AiSummaryException(
        'AI response did not contain a valid trend value.',
      );
    }

    final validCodes = codeToStat.keys.toSet();
    final rawSummary = (parsed['summary'] as String?)?.trim() ?? '';
    if (rawSummary.isEmpty) {
      throw const AiSummaryException('AI response summary was empty.');
    }

    final observations = _extractStringList(parsed['observations'])
        .map((s) => _rehydrateCodes(s, codeToStat, validCodes))
        .toList();

    final recommendedActions = _extractStringList(parsed['recommendedActions'])
        .map((s) => _rehydrateCodes(s, codeToStat, validCodes))
        .toList();

    final rawAtRisk = parsed['atRiskStudents'];
    final atRiskStudents = <HydratedAtRiskStudent>[];
    final seenCodes = <String>{};

    if (rawAtRisk is List) {
      for (final item in rawAtRisk) {
        if (item is! Map) continue;
        final code = (item['code'] as String?)?.trim().toUpperCase() ?? '';
        // Validate strictly against known input codes to prevent hallucinations.
        final stat = codeToStat[code];
        if (stat == null || seenCodes.contains(code)) continue;
        seenCodes.add(code);

        final rawReason = (item['reason'] as String?)?.trim() ?? '';
        final hydratedReason = rawReason.isEmpty
            ? 'Attendance at ${stat.rate.toStringAsFixed(0)}% '
            '(${stat.presentCount}/${stat.totalSessions} sessions).'
            : _rehydrateCodes(rawReason, codeToStat, validCodes);

        atRiskStudents.add(
          HydratedAtRiskStudent(
            code: code,
            stat: stat,
            reason: hydratedReason,
          ),
        );
      }
    }

    return AiAttendanceSummary(
      trend: trend,
      summary: _rehydrateCodes(rawSummary, codeToStat, validCodes),
      observations: observations,
      atRiskStudents: atRiskStudents,
      recommendedActions: recommendedActions,
      anonymizedStudentCount: sortedStudents.length,
      generatedAt: DateTime.now(),
    );
  }

  static List<String> _extractStringList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  static String _rehydrateCodes(
      String text,
      Map<String, StudentAttendanceStat> codeToStat,
      Set<String> validCodes,
      ) {
    return text.replaceAllMapped(_codePattern, (match) {
      final code = match.group(0)!.toUpperCase();
      if (!validCodes.contains(code)) {
        return '[unverified-ref]';
      }
      final stat = codeToStat[code];
      return stat?.student.name ?? code;
    });
  }

  static String _formatDate(DateTime? dt) {
    if (dt == null) return 'Unknown';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)}';
  }

  static String _mapAiError(Object error) {
    final msg = error.toString();
    if (msg.contains('firebase-ai') ||
        msg.contains('PERMISSION_DENIED') ||
        msg.contains('API has not been used')) {
      return 'Firebase AI Logic is not enabled yet. Enable Gemini Developer API in Firebase Console → AI Logic, then retry.';
    }
    if (msg.contains('SocketException') || msg.contains('unavailable')) {
      return 'Network unavailable. Connect to the internet and try again.';
    }
    return 'AI analysis failed: $msg';
  }
}