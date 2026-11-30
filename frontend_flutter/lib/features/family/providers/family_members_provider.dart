import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../services/family_member_service.dart';
import '../../../shared/domain/models/family_member_model.dart';

/// 记录归属范围（V6 T13 范围切换器）
///
/// self   = 本人（member_id 为空的记录，A8 兼容）
/// member = 某个家庭成员
/// family = 全家（只读聚合，不能作为记录对象）
enum MemberScopeKind { self_, member, family }

class MemberScope {
  final MemberScopeKind kind;
  final int? memberId;
  final String displayName;

  const MemberScope._({
    required this.kind,
    this.memberId,
    required this.displayName,
  });

  static const MemberScope self =
      MemberScope._(kind: MemberScopeKind.self_, displayName: '我');

  /// 读过滤参数：self → 0（本人记录）；member → id；family → null（不过滤）
  int? get queryMemberId {
    switch (kind) {
      case MemberScopeKind.self_:
        return 0;
      case MemberScopeKind.member:
        return memberId;
      case MemberScopeKind.family:
        return null;
    }
  }

  bool get isFamily => kind == MemberScopeKind.family;
}

class FamilyMembersState {
  final List<FamilyMember> members;
  final bool loaded;
  final bool loading;
  final MemberScope scope;

  /// 上次记录归属的成员（"从全家进记录默认上次那位"）
  final int? lastRecordMemberId;

  const FamilyMembersState({
    this.members = const [],
    this.loaded = false,
    this.loading = false,
    this.scope = MemberScope.self,
    this.lastRecordMemberId,
  });

  /// 启用中的成员（切换器/归属选择只用启用成员；停用的禁止再选）
  List<FamilyMember> get activeMembers =>
      members.where((m) => m.isActive).toList();

  /// 无成员账号（A8：界面与现状一致，切换器不显示）
  bool get hasNoMembers => loaded && activeMembers.isEmpty;

  FamilyMember? byId(int id) {
    for (final m in members) {
      if (m.id == id) return m;
    }
    return null;
  }
}

class FamilyMembersController extends StateNotifier<FamilyMembersState> {
  FamilyMembersController() : super(const FamilyMembersState());

  static const Object _unset = Object();

  final FamilyMemberService _service = FamilyMemberService();

  /// 拉一次成员列表（已加载则跳过；切换器/首页共用）
  Future<void> ensureLoaded() async {
    if (state.loaded || state.loading) return;
    await refresh();
  }

  Future<void> refresh() async {
    state = _copyWith(loading: true);
    final resp = await _service.getMembers();
    if (!resp.isSuccess || resp.data == null) {
      // 拉取失败保持已加载标记，避免反复重试卡住界面；无成员=不显示切换器
      state = _copyWith(loading: false, loaded: true);
      return;
    }
    final data = resp.data!;
    // 当前 scope 指向的成员被停用/删除时回落本人
    var scope = state.scope;
    if (scope.kind == MemberScopeKind.member &&
        data.members.where((m) => m.id == scope.memberId && m.isActive).isEmpty) {
      scope = MemberScope.self;
    }
    state = FamilyMembersState(
      members: data.members,
      loaded: true,
      loading: false,
      scope: scope,
    );
  }

  void selectSelf() {
    state = _copyWith(scope: MemberScope.self);
  }

  void selectMember(int memberId) {
    final member = state.byId(memberId);
    if (member == null || !member.isActive) return;
    state = _copyWith(
      scope: MemberScope._(
        kind: MemberScopeKind.member,
        memberId: memberId,
        displayName: member.displayName,
      ),
    );
  }

  void selectFamily() {
    state = _copyWith(
      scope: const MemberScope._(
        kind: MemberScopeKind.family,
        displayName: '全家',
      ),
    );
  }

  /// 记录归属完成后回填"上次那位"
  void setLastRecordMember(int memberId) {
    state = _copyWith(lastRecordMemberId: memberId);
  }

  FamilyMembersState _copyWith({
    List<FamilyMember>? members,
    bool? loaded,
    bool? loading,
    MemberScope? scope,
    Object? lastRecordMemberId = _unset,
  }) {
    return FamilyMembersState(
      members: members ?? state.members,
      loaded: loaded ?? state.loaded,
      loading: loading ?? state.loading,
      scope: scope ?? state.scope,
      lastRecordMemberId: identical(lastRecordMemberId, _unset)
          ? state.lastRecordMemberId
          : lastRecordMemberId as int?,
    );
  }
}

/// 全局成员列表 + 当前归属范围
final familyMembersProvider =
    StateNotifierProvider<FamilyMembersController, FamilyMembersState>(
  (ref) => FamilyMembersController(),
);

/// 调试用（不抛生产日志）
@visibleForTesting
FamilyMembersState debugFamilyMembersState(
        FamilyMembersController controller) =>
    controller.state;
