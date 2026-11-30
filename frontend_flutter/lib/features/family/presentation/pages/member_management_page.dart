import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../services/family_member_service.dart';
import '../../../../shared/domain/models/api_response.dart';
import '../../../../shared/domain/models/family_member_model.dart';
import '../../providers/family_members_provider.dart';

/// 成员管理页（V6 T12）：列表 / 新建 / 编辑 / 停用
///
/// - 成员不需要注册账号（is_managed=true 全程代管）
/// - 8 人上限前端预校验，超限禁用新建入口
/// - 停用后历史保留，禁止再被选为归属对象；可重新启用
/// - 增删改后同步刷新 familyMembersProvider，历史页切换器立即感知（否则要重启 App）
class MemberManagementPage extends ConsumerStatefulWidget {
  const MemberManagementPage({super.key});

  @override
  ConsumerState<MemberManagementPage> createState() =>
      _MemberManagementPageState();
}

class _MemberManagementPageState extends ConsumerState<MemberManagementPage> {
  final FamilyMemberService _service = FamilyMemberService();

  List<FamilyMember> _members = [];
  bool _loading = true;
  bool _showInactive = false;
  String? _error;

  int get _activeCount => _members.where((m) => m.isActive).length;
  bool get _capacityFull => _activeCount >= 8;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final resp = await _service.getMembers(includeInactive: _showInactive);
    if (!mounted) return;
    if (resp.isSuccess && resp.data != null) {
      setState(() {
        _members = resp.data!.members;
        _loading = false;
      });
    } else {
      setState(() {
        _error = resp.message;
        _loading = false;
      });
    }
  }

  // ------------------------------------------------------------
  // 新建 / 编辑表单（底部弹窗）
  // ------------------------------------------------------------

  Future<void> _showMemberForm({FamilyMember? existing}) async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _MemberFormSheet(member: existing),
    );
    if (created == true) {
      _load();
      _syncScopeProvider();
    }
  }

  /// 让历史页/记录归属处的成员范围切换器立即感知成员变化
  void _syncScopeProvider() {
    ref.read(familyMembersProvider.notifier).refresh();
  }

  Future<void> _toggleActive(FamilyMember member) async {
    final action = member.isActive ? '停用' : '启用';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$action「${member.displayName}」？'),
        content: Text(
          member.isActive
              ? '停用后历史记录保留，但不能再被选为记录归属对象。'
              : '启用后该成员可重新被选为记录归属对象。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final resp = member.isActive
        ? await _service.deactivateMember(member.id)
        : await _service.activateMember(member.id);
    if (!mounted) return;
    if (resp.isSuccess) {
      _load();
      _syncScopeProvider();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(resp.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('家庭成员'),
        actions: [
          IconButton(
            icon: Icon(
              _showInactive ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            ),
            tooltip: _showInactive ? '隐藏已停用' : '显示已停用',
            onPressed: () {
              setState(() => _showInactive = !_showInactive);
              _load();
            },
          ),
        ],
      ),
      // 主题将 FAB 限定为 56×56 圆形，这里与健康目标页「新建目标」一致：
      // 两字一行、上下两行居中，避免长标签折行后溢出圆外
      floatingActionButton: FloatingActionButton(
        onPressed: _capacityFull ? null : () => _showMemberForm(),
        tooltip: _capacityFull ? '已达 8 人上限' : '添加成员',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _capacityFull ? '已达' : '添加',
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 14,
                height: 1.2,
              ),
            ),
            Text(
              _capacityFull ? '上限' : '成员',
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 14,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _buildError(theme)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
                    children: [
                      Text(
                        '共 ${_members.where((m) => m.isActive).length} 位启用成员'
                        '（上限 8 人）',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ..._members.map(_buildMemberCard),
                      if (_members.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 48),
                          child: Center(
                            child: Text(
                              _showInactive ? '没有已停用的成员' : '还没有添加家庭成员',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
    );
  }

  Widget _buildError(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(_error ?? '加载失败', style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
          FilledButton.tonal(onPressed: _load, child: const Text('重试')),
        ],
      ),
    );
  }

  Widget _buildMemberCard(FamilyMember member) {
    final theme = Theme.of(context);
    final inactive = !member.isActive;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: inactive ? null : () => _showMemberForm(existing: member),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: inactive
                    ? theme.colorScheme.surfaceContainerHighest
                    : theme.colorScheme.primaryContainer,
                child: Text(
                  member.displayName.isNotEmpty
                      ? member.displayName.characters.first
                      : '?',
                  style: TextStyle(
                    color: inactive
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            member.displayName,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: inactive
                                  ? theme.colorScheme.onSurfaceVariant
                                  : null,
                              decoration:
                                  inactive ? TextDecoration.lineThrough : null,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        _buildTag(theme, member.memberTypeLabel),
                        if (inactive) ...[
                          const SizedBox(width: 6),
                          _buildTag(theme, '已停用'),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      member.aliasList.isEmpty
                          ? '无别名（语音点名用不上）'
                          : '别名：${member.aliasList.join('、')}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: member.isActive ? '停用' : '启用',
                icon: Icon(
                  member.isActive
                      ? Icons.person_remove_outlined
                      : Icons.person_add_outlined,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                onPressed: () => _toggleActive(member),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTag(ThemeData theme, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

// ============================================================
// 新建 / 编辑表单
// ============================================================

class _MemberFormSheet extends StatefulWidget {
  final FamilyMember? member;
  const _MemberFormSheet({this.member});

  @override
  State<_MemberFormSheet> createState() => _MemberFormSheetState();
}

class _MemberFormSheetState extends State<_MemberFormSheet> {
  late final TextEditingController _nameCtrl =
      TextEditingController(text: widget.member?.displayName ?? '');
  late final TextEditingController _aliasCtrl =
      TextEditingController(text: widget.member?.alias ?? '');
  late final TextEditingController _birthYearCtrl =
      TextEditingController(text: widget.member?.birthYear?.toString() ?? '');
  late int _memberType = widget.member?.memberType ?? 0;
  bool _submitting = false;

  static const _typeOptions = {
    0: '成人',
    1: '老人',
    2: '儿童',
    3: '其他',
  };

  bool get _isEdit => widget.member != null;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _aliasCtrl.dispose();
    _birthYearCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写称呼（显示名）')),
      );
      return;
    }
    int? birthYear;
    if (_birthYearCtrl.text.trim().isNotEmpty) {
      birthYear = int.tryParse(_birthYearCtrl.text.trim());
      if (birthYear == null || birthYear < 1900 || birthYear > 2100) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('出生年份需在 1900–2100 之间')),
        );
        return;
      }
    }
    setState(() => _submitting = true);
    final service = FamilyMemberService();
    final ApiResponse<FamilyMember> resp;
    if (_isEdit) {
      resp = await service.updateMember(
        widget.member!.id,
        displayName: name,
        alias: _aliasCtrl.text.trim(),
        memberType: _memberType,
        birthYear: birthYear,
      );
    } else {
      resp = await service.createMember(
        displayName: name,
        alias: _aliasCtrl.text.trim(),
        memberType: _memberType,
        birthYear: birthYear,
      );
    }
    if (!mounted) return;
    setState(() => _submitting = false);
    if (resp.isSuccess) {
      Navigator.pop(context, true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(resp.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _isEdit ? '编辑成员' : '添加家庭成员',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _nameCtrl,
            maxLength: 32,
            decoration: const InputDecoration(
              labelText: '称呼（显示名）',
              hintText: '如：奶奶、爸爸、小宝',
              counterText: '',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _aliasCtrl,
            maxLength: 128,
            decoration: const InputDecoration(
              labelText: '别名（语音点名用，逗号分隔）',
              hintText: '如：妈,妈妈,老妈',
              counterText: '',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: _typeOptions.entries.map((entry) {
              final selected = _memberType == entry.key;
              return ChoiceChip(
                label: Text(entry.value),
                selected: selected,
                onSelected: (_) => setState(() => _memberType = entry.key),
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _birthYearCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '出生年份（可选）',
              hintText: '如：1952',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: _submitting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(_isEdit ? '保存' : '创建'),
          ),
        ],
      ),
    );
  }
}
