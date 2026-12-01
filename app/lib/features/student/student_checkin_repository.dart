import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import '../../core/constants/app_constants.dart';
import '../../models/group_model.dart';
import '../../models/presence_model.dart';
import '../../models/session_model.dart';
import '../../models/subject_model.dart';

class CheckInResult {
  final bool accepted;
  final String title;
  final String message;
  final String? sessionDetails;
  final double? distanceMeters;
  final bool needsLocationSettings;
  final bool needsAppSettings;

  const CheckInResult._({
    required this.accepted,
    required this.title,
    required this.message,
    this.sessionDetails,
    this.distanceMeters,
    this.needsLocationSettings = false,
    this.needsAppSettings = false,
  });

  factory CheckInResult.success({
    required String message,
    String? sessionDetails,
    required double distanceMeters,
  }) {
    return CheckInResult._(
      accepted: true,
      title: 'Check-In Confirmed',
      message: message,
      sessionDetails: sessionDetails,
      distanceMeters: distanceMeters,
    );
  }

  factory CheckInResult.refused({
    required String title,
    required String message,
    bool needsLocationSettings = false,
    bool needsAppSettings = false,
  }) {
    return CheckInResult._(
      accepted: false,
      title: title,
      message: message,
      needsLocationSettings: needsLocationSettings,
      needsAppSettings: needsAppSettings,
    );
  }
}

class StudentCheckInRepository {
  final FirebaseFirestore _firestore;

  StudentCheckInRepository({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  Stream<GroupModel?> watchGroup(String groupId) {
    return _firestore
        .collection(AppConstants.groupsCollection)
        .doc(groupId)
        .snapshots()
        .map((doc) => doc.exists ? GroupModel.fromFirestore(doc) : null);
  }

  Stream<List<SubjectModel>> watchAllSubjects() {
    return _firestore
        .collection(AppConstants.subjectsCollection)
        .snapshots()
        .map((snap) => snap.docs.map(SubjectModel.fromFirestore).toList());
  }

  Stream<List<SessionModel>> watchOpenSessionsForGroup(String groupId) {
    return _firestore
        .collection(AppConstants.sessionsCollection)
        .where('groupId', isEqualTo: groupId)
        .snapshots()
        .map((snap) {
      final open = snap.docs
          .map(SessionModel.fromFirestore)
          .where((s) => s.isOpen)
          .toList();
      open.sort((a, b) {
        final aTime = a.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });
      return open;
    });
  }

  Stream<List<SessionModel>> watchGroupSessions(String groupId) {
    return _firestore
        .collection(AppConstants.sessionsCollection)
        .where('groupId', isEqualTo: groupId)
        .snapshots()
        .map((snap) {
      final list = snap.docs.map(SessionModel.fromFirestore).toList();
      list.sort((a, b) {
        final aTime = a.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.openedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });
      return list;
    });
  }


  Stream<PresenceModel?> watchMySessionPresence({
    required String sessionId,
    required String studentUid,
  }) {
    return _firestore
        .collection(AppConstants.sessionsCollection)
        .doc(sessionId)
        .collection(AppConstants.presencesSubcollection)
        .doc(studentUid)
        .snapshots()
        .map((doc) => doc.exists ? PresenceModel.fromFirestore(doc) : null);
  }

  Future<CheckInResult> submitQrCheckIn({
    required String rawQrValue,
    required String studentUid,
    required String? studentGroupId,
  }) async {
    if (studentGroupId == null || studentGroupId.isEmpty) {
      return CheckInResult.refused(
        title: 'No Group Assigned',
        message: 'Your student profile is not assigned to a group.',
      );
    }

    // 1. Parse QR JSON payload {"sid": "...", "t": "..."}
    final parsed = _parsePayload(rawQrValue);
    if (parsed == null) {
      return CheckInResult.refused(
        title: 'Invalid QR Code',
        message: 'This QR code is not a valid QR-Attend session code.',
      );
    }
    final (sessionId, token) = parsed;

    // 2. Load session document (rules allow read only when student's groupId matches).
    late final DocumentSnapshot<Map<String, dynamic>> sessionSnap;
    try {
      sessionSnap = await _firestore
          .collection(AppConstants.sessionsCollection)
          .doc(sessionId)
          .get();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        return CheckInResult.refused(
          title: 'Wrong Group or Invalid Session',
          message:
          'This session either belongs to a different group or does not exist.',
        );
      }
      return CheckInResult.refused(
        title: 'Network Error',
        message: e.message ?? 'Could not verify the session (${e.code}).',
      );
    }

    if (!sessionSnap.exists) {
      return CheckInResult.refused(
        title: 'Session Not Found',
        message: 'This attendance session no longer exists.',
      );
    }

    final session = SessionModel.fromFirestore(sessionSnap);
    if (session.groupId != studentGroupId) {
      return CheckInResult.refused(
        title: 'Wrong Group',
        message: 'This attendance session is not for your group.',
      );
    }

    if (!session.isOpen) {
      return CheckInResult.refused(
        title: 'Session Closed',
        message: 'Attendance check-in has already been closed by the teacher.',
      );
    }

    // 3. Check if already marked present (QR or manual).
    final presenceRef = _firestore
        .collection(AppConstants.sessionsCollection)
        .doc(sessionId)
        .collection(AppConstants.presencesSubcollection)
        .doc(studentUid);

    try {
      final existingSnap = await presenceRef.get();
      if (existingSnap.exists) {
        final existing = PresenceModel.fromFirestore(existingSnap);
        return CheckInResult.refused(
          title: 'Already Checked In',
          message: existing.isManual
              ? 'Your teacher has already marked you present manually for this session.'
              : 'You have already checked in for this session.',
        );
      }
    } on FirebaseException catch (e) {
      return CheckInResult.refused(
        title: 'Verification Failed',
        message: e.message ?? 'Could not check your attendance status.',
      );
    }

    // 4. Acquire GPS position & compute Haversine distance (NFR-9: only distance is saved).
    final locationOutcome = await _acquirePosition();
    if (locationOutcome.errorResult != null) {
      return locationOutcome.errorResult!;
    }
    final position = locationOutcome.position!;

    final distanceMeters = Geolocator.distanceBetween(
      position.latitude,
      position.longitude,
      session.refLat,
      session.refLng,
    );

    if (distanceMeters >= AppConstants.maxAllowedDistanceMeters) {
      return CheckInResult.refused(
        title: 'Too Far From Classroom',
        message:
        'You are ${distanceMeters.round()} m from the classroom '
            '(maximum allowed is ${AppConstants.maxAllowedDistanceMeters.round()} m).',
      );
    }

    // 5. Write presence document (rules verify token freshness & < 100 m).
    try {
      await presenceRef.set({
        'studentId': studentUid,
        'token': token,
        'distance': distanceMeters,
        'isManual': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        // Re-check if session closed in the meantime vs expired QR token.
        try {
          final latest = await sessionSnap.reference.get();
          if (latest.exists &&
              !SessionModel.fromFirestore(latest).isOpen) {
            return CheckInResult.refused(
              title: 'Session Closed',
              message: 'The teacher closed this session before check-in completed.',
            );
          }
        } catch (_) {}

        return CheckInResult.refused(
          title: 'Expired or Invalid QR Code',
          message:
          'This QR code has expired. Please scan the latest QR code on screen.',
        );
      }
      return CheckInResult.refused(
        title: 'Check-In Failed',
        message: e.message ?? 'Could not save attendance (${e.code}).',
      );
    }

    // Fetch subject display label best-effort.
    String details = 'Room ${session.room}';
    try {
      final subDoc = await _firestore
          .collection(AppConstants.subjectsCollection)
          .doc(session.subjectId)
          .get();
      if (subDoc.exists) {
        final subject = SubjectModel.fromFirestore(subDoc);
        details = '${subject.code} · ${subject.name} · Room ${session.room}';
      }
    } catch (_) {}

    return CheckInResult.success(
      message:
      'Attendance recorded (${distanceMeters.round()} m from classroom).',
      sessionDetails: details,
      distanceMeters: distanceMeters,
    );
  }

  (String, String)? _parsePayload(String raw) {
    try {
      final decoded = jsonDecode(raw.trim());
      if (decoded is! Map<String, dynamic>) return null;
      final sid = decoded['sid'];
      final token = decoded['t'];
      if (sid is! String || token is! String) return null;
      if (sid.trim().isEmpty || token.trim().isEmpty) return null;
      return (sid.trim(), token.trim());
    } catch (_) {
      return null;
    }
  }

  Future<({Position? position, CheckInResult? errorResult})>
  _acquirePosition() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return (
      position: null,
      errorResult: CheckInResult.refused(
        title: 'Location Disabled',
        message:
        'GPS / Location services are turned off. Enable GPS and scan again.',
        needsLocationSettings: true,
      ),
      );
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied) {
      return (
      position: null,
      errorResult: CheckInResult.refused(
        title: 'Location Permission Required',
        message:
        'Location permission is required to verify you are inside the classroom.',
      ),
      );
    }

    if (permission == LocationPermission.deniedForever) {
      return (
      position: null,
      errorResult: CheckInResult.refused(
        title: 'Location Permission Denied',
        message:
        'Location permission is permanently denied. Enable it in App Settings.',
        needsAppSettings: true,
      ),
      );
    }

    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      return (position: position, errorResult: null);
    } catch (e) {
      return (
      position: null,
      errorResult: CheckInResult.refused(
        title: 'GPS Signal Unavailable',
        message: 'Could not determine your GPS location. Try again near a window or outdoors.',
      ),
      );
    }
  }
}