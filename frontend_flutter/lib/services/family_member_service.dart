import 'package:flutter/foundation.dart';
import '../core/services/api_service.dart';
import '../shared/domain/models/api_response.dart';
import '../shared/domain/models/family_member_model.dart';

/// 家庭成员服务（V6 多成员归属）
///
/// 对接后端 /api/family/members 系列（契约 C1/C3）与成员级汇总（T14）。
/// 成员不需要注册账号；8 人上限由后端兜底，前端在页面层预校验。
class FamilyMemberService {
  final ApiService _apiService = ApiService();

  /// 获取家庭成员列表（App 用户模式）
  ///
  /// includeInactive=true 时携带已停用成员（管理页需要）。
  Future<ApiResponse<FamilyMembersData>> getMembers({
    bool includeInactive = false,
  }) async {
    try {
      final response = await _apiService.get(
        '/family/members',
        queryParameters: {
          if (includeInactive) 'include_inactive': true,
        },
      );
      if (response.success && response.data != null) {
        final data = FamilyMembersData.fromJson(response.data as Map<String, dynamic>);
        return ApiResponse<FamilyMembersData>.success(
          message: response.message,
          data: data,
        );
      }
      return ApiResponse<FamilyMembersData>.failure(
        message: response.message.isNotEmpty ? response.message : '获取家庭成员失败',
      );
    } catch (e) {
      debugPrint('[FamilyMemberService] getMembers error: $e');
      return ApiResponse<FamilyMembersData>.failure(message: '获取家庭成员失败: $e');
    }
  }

  /// 创建成员（上限 8 人，超过后端拒绝）
  Future<ApiResponse<FamilyMember>> createMember({
    required String displayName,
    String? alias,
    int memberType = 0,
    int? birthYear,
    int sortOrder = 0,
  }) async {
    try {
      final response = await _apiService.post('/family/members', data: {
        'display_name': displayName,
        if (alias != null && alias.trim().isNotEmpty) 'alias': alias.trim(),
        'member_type': memberType,
        if (birthYear != null) 'birth_year': birthYear,
        'sort_order': sortOrder,
      });
      if (response.success && response.data != null) {
        return ApiResponse<FamilyMember>.success(
          message: response.message,
          data: FamilyMember.fromJson(response.data as Map<String, dynamic>),
        );
      }
      return ApiResponse<FamilyMember>.failure(
        message: response.message.isNotEmpty ? response.message : '创建成员失败',
      );
    } catch (e) {
      debugPrint('[FamilyMemberService] createMember error: $e');
      return ApiResponse<FamilyMember>.failure(message: '创建成员失败: $e');
    }
  }

  /// 编辑成员（部分更新）；isActive=false 为停用：历史保留、不可再新增归属
  Future<ApiResponse<FamilyMember>> updateMember(
    int memberId, {
    String? displayName,
    String? alias,
    int? memberType,
    int? birthYear,
    bool? isActive,
    int? sortOrder,
  }) async {
    try {
      // ApiService.request 返回 dio 原始 Response，这里手动按 BaseResponse 解包
      final raw = await _apiService.request(
        'PATCH',
        '/family/members/$memberId',
        data: {
          if (displayName != null) 'display_name': displayName,
          if (alias != null) 'alias': alias.trim(),
          if (memberType != null) 'member_type': memberType,
          if (birthYear != null) 'birth_year': birthYear,
          if (isActive != null) 'is_active': isActive,
          if (sortOrder != null) 'sort_order': sortOrder,
        },
      );
      final body = raw.data;
      if (body is Map<String, dynamic> &&
          body['success'] == true &&
          body['data'] != null) {
        return ApiResponse<FamilyMember>.success(
          message: body['message'] as String? ?? '更新成员成功',
          data: FamilyMember.fromJson(body['data'] as Map<String, dynamic>),
        );
      }
      return ApiResponse<FamilyMember>.failure(
        message: body is Map<String, dynamic> && body['message'] is String
            ? body['message'] as String
            : '更新成员失败',
      );
    } catch (e) {
      debugPrint('[FamilyMemberService] updateMember error: $e');
      return ApiResponse<FamilyMember>.failure(message: '更新成员失败: $e');
    }
  }

  /// 停用成员（历史保留、不可再被选为归属对象）
  Future<ApiResponse<FamilyMember>> deactivateMember(int memberId) {
    return updateMember(memberId, isActive: false);
  }

  /// 重新启用成员
  Future<ApiResponse<FamilyMember>> activateMember(int memberId) {
    return updateMember(memberId, isActive: true);
  }

  /// 修改已落库记录归属（契约 C7 / A6 ≤2 步纠错）。
  /// member_id 传 null 表示归属本人；App 端 attributed_by 固定 manual。
  Future<ApiResponse<Map<String, dynamic>>> changeRecordAttribution({
    required String recordType,
    required int recordId,
    int? memberId,
  }) async {
    try {
      final response = await _apiService.post(
        '/family/attribution/change',  // 路由前缀 /api/family，无 members 段
        data: {
          'record_type': recordType,
          'record_id': recordId,
          'member_id': memberId,
          'attributed_by': 'manual',
        },
      );
      if (response.success && response.data != null) {
        return ApiResponse<Map<String, dynamic>>.success(
          message: response.message,
          data: response.data as Map<String, dynamic>,
        );
      }
      return ApiResponse<Map<String, dynamic>>.failure(
        message: response.message.isNotEmpty ? response.message : '归属修改失败',
      );
    } catch (e) {
      debugPrint('[FamilyMemberService] changeRecordAttribution error: $e');
      return ApiResponse<Map<String, dynamic>>.failure(
          message: '归属修改失败: $e');
    }
  }

  /// 称呼解析（契约 C3）：ASR 文本 → 成员；匹配不到不猜（resolved=false）
  Future<ApiResponse<MemberResolveResult>> resolveCalling(String text) async {
    try {
      final response = await _apiService.post(
        '/family/members/resolve',
        data: {'text': text},
      );
      if (response.success && response.data != null) {
        final d = response.data as Map<String, dynamic>;
        return ApiResponse<MemberResolveResult>.success(
          message: response.message,
          data: MemberResolveResult(
            resolved: d['resolved'] as bool? ?? false,
            memberId: (d['member_id'] as num?)?.toInt(),
            displayName: d['display_name'] as String?,
            reason: d['reason'] as String?,
          ),
        );
      }
      return ApiResponse<MemberResolveResult>.failure(
        message: response.message.isNotEmpty ? response.message : '解析失败',
      );
    } catch (e) {
      debugPrint('[FamilyMemberService] resolveCalling error: $e');
      return ApiResponse<MemberResolveResult>.failure(message: '解析失败: $e');
    }
  }

  /// 成员级今日汇总（T14）
  Future<ApiResponse<Map<String, dynamic>>> getDailySummary() async {
    try {
      final response = await _apiService.get('/family/members/daily-summary');
      if (response.success && response.data != null) {
        return ApiResponse<Map<String, dynamic>>.success(
          message: response.message,
          data: response.data as Map<String, dynamic>,
        );
      }
      return ApiResponse<Map<String, dynamic>>.failure(
        message: response.message.isNotEmpty ? response.message : '获取汇总失败',
      );
    } catch (e) {
      return ApiResponse<Map<String, dynamic>>.failure(message: '获取汇总失败: $e');
    }
  }

  /// 成员级周报（T14，PRD F6）
  Future<ApiResponse<Map<String, dynamic>>> getWeeklyReport() async {
    try {
      final response = await _apiService.get('/family/members/weekly-report');
      if (response.success && response.data != null) {
        return ApiResponse<Map<String, dynamic>>.success(
          message: response.message,
          data: response.data as Map<String, dynamic>,
        );
      }
      return ApiResponse<Map<String, dynamic>>.failure(
        message: response.message.isNotEmpty ? response.message : '获取周报失败',
      );
    } catch (e) {
      return ApiResponse<Map<String, dynamic>>.failure(message: '获取周报失败: $e');
    }
  }
}

/// 称呼解析结果
class MemberResolveResult {
  final bool resolved;
  final int? memberId;
  final String? displayName;

  /// 未命中原因：no_match / ambiguous / inactive
  final String? reason;

  const MemberResolveResult({
    required this.resolved,
    this.memberId,
    this.displayName,
    this.reason,
  });
}
