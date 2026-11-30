import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/themes/app_colors.dart';
import '../../providers/family_members_provider.dart';

/// 记录归属范围切换器（V6 T13）：成员 A｜成员 B｜我｜全家
///
/// - 顶部胶囊 chips，切换只触发数据重拉（onChanged），不换页面结构（§7.3）
/// - >5 个启用成员时收进"更多"底部弹窗
/// - 无成员账号不渲染（A8：界面与现状一致）
/// - 宠物会话全链路免疫：宠物模式下由调用方隐藏本组件
class MemberScopeSwitcher extends ConsumerStatefulWidget {
  /// scope 变化回调（不含内部初始化）
  final VoidCallback? onChanged;

  /// 只读模式：隐藏"全家"聚合入口（如记录归属选择场景）
  final bool allowFamily;

  const MemberScopeSwitcher({
    super.key,
    this.onChanged,
    this.allowFamily = true,
  });

  @override
  ConsumerState<MemberScopeSwitcher> createState() =>
      _MemberScopeSwitcherState();
}

class _MemberScopeSwitcherState extends ConsumerState<MemberScopeSwitcher> {
  /// 直接展示的最大成员数（超出收进"更多"）
  static const int _maxVisible = 5;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(familyMembersProvider.notifier).ensureLoaded();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(familyMembersProvider);
    // A8：无成员账号不渲染，界面与现状一致
    if (!state.loaded || state.hasNoMembers) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final active = state.activeMembers;
    final visible = active.length > _maxVisible
        ? active.sublist(0, _maxVisible - 1)
        : active;
    final hasMore = active.length > visible.length;

    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        children: [
          _buildChip(
            theme,
            label: '我',
            selected: state.scope.kind == MemberScopeKind.self_,
            onTap: () => _select(() {
              ref.read(familyMembersProvider.notifier).selectSelf();
            }),
          ),
          ...visible.map((m) => _buildChip(
                theme,
                label: m.displayName,
                selected: state.scope.kind == MemberScopeKind.member &&
                    state.scope.memberId == m.id,
                onTap: () => _select(() {
                  ref
                      .read(familyMembersProvider.notifier)
                      .selectMember(m.id);
                }),
              )),
          if (hasMore)
            _buildChip(
              theme,
              label: '更多',
              selected: state.scope.kind == MemberScopeKind.member &&
                  !visible.any((m) => m.id == state.scope.memberId),
              icon: Icons.expand_more,
              onTap: _showMoreSheet,
            ),
          if (widget.allowFamily)
            _buildChip(
              theme,
              label: '全家',
              selected: state.scope.isFamily,
              onTap: () => _select(() {
                ref.read(familyMembersProvider.notifier).selectFamily();
              }),
            ),
        ],
      ),
    );
  }

  void _select(VoidCallback action) {
    final before = ref.read(familyMembersProvider).scope;
    action();
    final after = ref.read(familyMembersProvider).scope;
    if (before != after) widget.onChanged?.call();
  }

  /// "更多"底部弹窗（>5 成员）
  void _showMoreSheet() {
    final state = ref.read(familyMembersProvider);
    final visible = state.activeMembers.take(_maxVisible - 1).toList();
    final rest = state.activeMembers.skip(_maxVisible - 1).toList();
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('选择成员', style: Theme.of(ctx).textTheme.titleMedium),
            ),
            ...rest.map((m) => ListTile(
                  leading: CircleAvatar(
                    radius: 16,
                    backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                    child: Text(
                      m.displayName.characters.first,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  title: Text(m.displayName),
                  selected:
                      state.scope.memberId == m.id,
                  onTap: () {
                    Navigator.pop(ctx);
                    _select(() {
                      ref
                          .read(familyMembersProvider.notifier)
                          .selectMember(m.id);
                    });
                  },
                )),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.check_circle_outline),
              title: const Text('我'),
              selected: state.scope.kind == MemberScopeKind.self_,
              onTap: () {
                Navigator.pop(ctx);
                _select(() {
                  ref.read(familyMembersProvider.notifier).selectSelf();
                });
              },
            ),
            if (widget.allowFamily)
              ListTile(
                leading: const Icon(Icons.home_outlined),
                title: const Text('全家'),
                selected: state.scope.isFamily,
                onTap: () {
                  Navigator.pop(ctx);
                  _select(() {
                    ref
                        .read(familyMembersProvider.notifier)
                        .selectFamily();
                  });
                },
              ),
            if (visible.isEmpty && rest.isEmpty)
              const ListTile(title: Text('暂无其他成员')),
          ],
        ),
      ),
    );
  }

  Widget _buildChip(
    ThemeData theme, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
    IconData? icon,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? AppColors.primary : theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? AppColors.primary : theme.dividerColor,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 14,
                  color: selected ? Colors.white : theme.colorScheme.onSurface,
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? Colors.white : theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
