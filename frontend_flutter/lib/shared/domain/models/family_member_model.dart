/// 家庭成员模型（V6 多成员归属）
///
/// 与后端 FamilyMemberOut 对齐；成员不需要注册账号，
/// is_managed=true 表示由主账号代管。
class FamilyMember {
  final int id;
  final String displayName;

  /// 别名，逗号分隔（语音点名匹配用），如 "妈,妈妈,老妈"
  final String? alias;
  final String? avatar;
  final int? birthYear;

  /// 0 成人 / 1 老人 / 2 儿童 / 3 其他
  final int memberType;

  /// 是否由主账号代管（无账号成员为 true）
  final bool isManaged;
  final bool isActive;
  final int sortOrder;

  const FamilyMember({
    required this.id,
    required this.displayName,
    this.alias,
    this.avatar,
    this.birthYear,
    this.memberType = 0,
    this.isManaged = true,
    this.isActive = true,
    this.sortOrder = 0,
  });

  factory FamilyMember.fromJson(Map<String, dynamic> json) {
    return FamilyMember(
      id: (json['id'] as num?)?.toInt() ?? 0,
      displayName: json['display_name'] as String? ?? '',
      alias: json['alias'] as String?,
      avatar: json['avatar'] as String?,
      birthYear: (json['birth_year'] as num?)?.toInt(),
      memberType: (json['member_type'] as num?)?.toInt() ?? 0,
      isManaged: json['is_managed'] as bool? ?? true,
      isActive: json['is_active'] as bool? ?? true,
      sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
    );
  }

  /// 成员类型显示名
  String get memberTypeLabel {
    switch (memberType) {
      case 1:
        return '老人';
      case 2:
        return '儿童';
      case 3:
        return '其他';
      default:
        return '成人';
    }
  }

  /// 别名列表（逗号分隔拆开，去空）
  List<String> get aliasList =>
      (alias ?? '').split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
}

/// GET /api/family/members 的完整响应 data
class FamilyMembersData {
  /// 服务端成员数据版本号（成员增删改、设备切换均 +1）
  final int version;

  /// 家庭默认成员（首个创建）；无启用成员时 null
  final int? defaultMemberId;
  final List<FamilyMember> members;

  const FamilyMembersData({
    required this.version,
    this.defaultMemberId,
    required this.members,
  });

  factory FamilyMembersData.fromJson(Map<String, dynamic> json) {
    final list = (json['members'] as List?) ?? const [];
    return FamilyMembersData(
      version: (json['version'] as num?)?.toInt() ?? 0,
      defaultMemberId: (json['default_member_id'] as num?)?.toInt(),
      members: list
          .whereType<Map<String, dynamic>>()
          .map(FamilyMember.fromJson)
          .toList(),
    );
  }
}
