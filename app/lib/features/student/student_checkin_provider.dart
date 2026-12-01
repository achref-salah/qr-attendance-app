import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/group_model.dart';
import '../../models/presence_model.dart';
import '../../models/session_model.dart';
import '../../models/subject_model.dart';
import '../auth/auth_provider.dart';
import 'student_checkin_repository.dart';

final studentCheckInRepositoryProvider = Provider<StudentCheckInRepository>((
    ref,
    ) {
  return StudentCheckInRepository();
});

final studentGroupProvider = StreamProvider<GroupModel?>((ref) {
  final groupId = ref.watch(currentUserProfileProvider).value?.groupId;
  if (groupId == null || groupId.isEmpty) return Stream.value(null);
  return ref.watch(studentCheckInRepositoryProvider).watchGroup(groupId);
});

final allSubjectsProvider = StreamProvider<List<SubjectModel>>((ref) {
  final authUser = ref.watch(firebaseAuthStateProvider).value;
  if (authUser == null) return Stream.value(const []);
  return ref.watch(studentCheckInRepositoryProvider).watchAllSubjects();
});

final studentOpenSessionsProvider = StreamProvider<List<SessionModel>>((ref) {
  final groupId = ref.watch(currentUserProfileProvider).value?.groupId;
  if (groupId == null || groupId.isEmpty) return Stream.value(const []);
  return ref
      .watch(studentCheckInRepositoryProvider)
      .watchOpenSessionsForGroup(groupId);
});

final mySessionPresenceProvider =
StreamProvider.family<PresenceModel?, String>((ref, sessionId) {
  final uid = ref.watch(firebaseAuthStateProvider).value?.uid;
  if (uid == null) return Stream.value(null);
  return ref
      .watch(studentCheckInRepositoryProvider)
      .watchMySessionPresence(sessionId: sessionId, studentUid: uid);
});

final studentGroupSessionsProvider = StreamProvider<List<SessionModel>>((ref) {
  final groupId = ref.watch(currentUserProfileProvider).value?.groupId;
  if (groupId == null || groupId.isEmpty) return Stream.value(const []);
  return ref
      .watch(studentCheckInRepositoryProvider)
      .watchGroupSessions(groupId);
});