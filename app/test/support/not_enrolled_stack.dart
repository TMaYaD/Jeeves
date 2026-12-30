import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/enrolment_state.dart';
import 'package:jeeves/sync/sync_stack.dart';

/// A stack whose only answer is that this device is not enrolled.
class NotEnrolledStack extends Fake implements SyncStack {
  @override
  Future<EnrolmentCeremonyStatus> readEnrolmentStatus() async =>
      const EnrolmentCeremonyStatus(
        state: EnrolmentState.notEnrolled,
        workspaceIds: [],
        registeredWorkspaceIds: [],
      );
}
