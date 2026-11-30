import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../../core/themes/app_colors.dart';
import '../../../core/themes/app_text_styles.dart';
import '../../../shared/domain/models/water_intake_model.dart';
import '../../../shared/presentation/widgets/animated_progress_circle.dart';
import '../../../services/water_service.dart';
import '../../../services/family_member_service.dart';
import '../../../shared/domain/models/family_member_model.dart';
import '../../../features/family/providers/family_members_provider.dart';

class WaterIntakeWidget extends ConsumerStatefulWidget {
  final VoidCallback? onTapDetails;
  final VoidCallback? onWaterRecorded;
  final DateTime selectedDate;
  final bool collapsible;
  final bool initiallyCollapsed;

  /// V6 T13：记录前解析归属（首页实现 scope 规则：成员 scope→该成员；全家→强制选人）
  final Future<int?> Function()? resolveRecordMember;

  const WaterIntakeWidget({
    super.key,
    this.onTapDetails,
    this.onWaterRecorded,
    required this.selectedDate,
    this.collapsible = false,
    this.initiallyCollapsed = false,
    this.resolveRecordMember,
  });

  @override
  ConsumerState<WaterIntakeWidget> createState() => _WaterIntakeWidgetState();
}

class _WaterIntakeWidgetState extends ConsumerState<WaterIntakeWidget>
    with TickerProviderStateMixin {
  final WaterService _waterService = WaterService();
  DailyWaterSummary? _summary;
  List<WaterIntakeRecord> _todayRecords = [];
  // V6 T20/F5：成员名映射（归属标注 + 改归属选择器）
  Map<int, String> _memberNames = {};
  bool _isLoading = true;
  bool _isOperating = false;
  late bool _collapsed = widget.initiallyCollapsed;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void didUpdateWidget(WaterIntakeWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedDate != widget.selectedDate) {
      _loadData();
    }
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final dateStr = widget.selectedDate.toIso8601String().substring(0, 10);
      // V6 T13：饮水读路径按 scope 过滤（0=本人、>0=成员、null=全家不过滤）
      final memberFilter =
          ref.read(familyMembersProvider).scope.queryMemberId;
      final summaryResult = await _waterService.getDailySummary(dateStr,
          intMemberIdFilter: memberFilter);
      final recordsResult = await _waterService.getWaterRecords(
        startDate: dateStr,
        endDate: dateStr,
        intMemberIdFilter: memberFilter,
      );
      final todayRecords = recordsResult.data ?? [];

      // 成员名映射（有成员记录时才拉）
      if (todayRecords.any((r) => r.memberId != null) &&
          _memberNames.isEmpty) {
        final membersResp = await FamilyMemberService().getMembers();
        if (membersResp.isSuccess && membersResp.data != null) {
          _memberNames = {
            for (final m in membersResp.data!.members) m.id: m.displayName,
          };
        }
      }

      if (mounted) {
        setState(() {
          _summary = summaryResult.data;
          _todayRecords = todayRecords;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _quickAdd({int amountMl = 250}) async {
    if (_isOperating) return;
    _isOperating = true;
    try {
      // V6 T13：按首页传入的 scope 规则解析归属
      // 返回 0=本人（不传 member_id）；>0=该成员；null=取消本次记录
      int? memberId;
      if (widget.resolveRecordMember != null) {
        final resolved = await widget.resolveRecordMember!();
        if (resolved == null) return;
        memberId = resolved > 0 ? resolved : null;
      }
      final result = await _waterService.addWaterIntake(
          amountMl: amountMl, recordedAt: widget.selectedDate,
          memberId: memberId);

      if (result.success) {
        await _loadData();
        widget.onWaterRecorded?.call();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已添加 ${amountMl}ml 饮水'),
              backgroundColor: AppColors.info,
              duration: const Duration(seconds: 1),
            ),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('添加失败: ${result.message}'),
              backgroundColor: AppColors.error,
              duration: const Duration(seconds: 3),
            ),
          );
        }
      }
    } finally {
      _isOperating = false;
    }
  }

  void _showCustomAmountDialog() {
    final controller = TextEditingController(text: '250');

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('记录饮水', style: AppTextStyles.h4),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 饮水量
                TextField(
                  controller: controller,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: '饮水量 (ml)',
                    hintText: '请输入饮水量',
                    suffixText: 'ml',
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8)),
                    filled: true,
                    fillColor: AppColors.backgroundSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [100, 200, 250, 500, 750].map((v) {
                    return ActionChip(
                      label: Text('${v}ml'),
                      onPressed: () => controller.text = v.toString(),
                      backgroundColor: AppColors.infoLight,
                      labelStyle: const TextStyle(color: AppColors.info),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            ElevatedButton(
              onPressed: () {
                final amount = int.tryParse(controller.text);
                if (amount != null && amount > 0) {
                  Navigator.pop(context);
                  _quickAdd(amountMl: amount);
                }
              },
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.info,
                  foregroundColor: AppColors.textInverse),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _undoLastRecord() async {
    if (_todayRecords.isEmpty || _isOperating) return;
    _isOperating = true;
    try {
      // 后端按 record_time DESC, id DESC 排序，first 即为最新记录
      final lastRecord = _todayRecords.first;
      final amountMl = lastRecord.amountMl;
      final result = await _waterService.deleteWaterRecord(lastRecord.id);
      if (result.success) {
        await _loadData();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已撤回 ${amountMl}ml 饮水记录'),
              backgroundColor: AppColors.info,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('撤回失败: ${result.message}'),
              backgroundColor: AppColors.error,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
    } finally {
      _isOperating = false;
    }
  }

  /// V6 F5/A6：饮水记录改归属（≤2 步：点记录 → 选成员），C7 attributed_by=manual
  Future<void> _changeWaterAttribution(WaterIntakeRecord record) async {
    final membersResp = await FamilyMemberService().getMembers();
    if (!mounted) return;
    final members = membersResp.isSuccess && membersResp.data != null
        ? membersResp.data!.members.where((m) => m.isActive).toList()
        : <FamilyMember>[];
    if (membersResp.isSuccess && membersResp.data != null) {
      _memberNames = {
        for (final m in membersResp.data!.members) m.id: m.displayName,
      };
    }

    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => SafeArea(
        child: Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(20),
              topRight: Radius.circular(20),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(top: 12, bottom: 8),
                decoration: BoxDecoration(
                  color: AppColors.infoLight,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('选择归属成员'),
                ),
              ),
              // V6：成员较多时防底部溢出（BOTTOM OVERFLOWED）
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        leading: const Icon(LucideIcons.user),
                        title: const Text('本人'),
                        onTap: () => Navigator.pop(
                            sheetCtx, {'member_id': null, 'name': null}),
                      ),
                      ...members.map(
                        (m) => ListTile(
                          leading: const Icon(LucideIcons.users),
                          title: Text(m.displayName),
                          onTap: () => Navigator.pop(sheetCtx,
                              {'member_id': m.id, 'name': m.displayName}),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );

    if (picked == null || !mounted) return;
    final newMemberId = picked['member_id'] as int?;
    if (newMemberId == record.memberId) return; // 未变化

    final resp = await FamilyMemberService().changeRecordAttribution(
      recordType: 'water',
      recordId: int.tryParse(record.id) ?? 0,
      memberId: newMemberId,
    );
    if (!mounted) return;
    if (resp.isSuccess) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(newMemberId == null
              ? '已改为本人'
              : '已改为 ${picked['name']}'),
          backgroundColor: AppColors.info,
          duration: const Duration(seconds: 1),
        ),
      );
      _loadData();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('修改失败: ${resp.message}')),
      );
    }
  }

  void _showGoalSettingDialog() {
    final currentGoal = _summary?.goalMl ?? 2000;
    final controller =
        TextEditingController(text: (currentGoal ~/ 1000).toString());
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('设置每日饮水目标', style: AppTextStyles.h4),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: '目标 (升)',
                hintText: '例如：2',
                suffixText: '升',
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                filled: true,
                fillColor: AppColors.backgroundSecondary,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: [1, 1.5, 2, 2.5, 3].map((v) {
                return ActionChip(
                  label: Text('${v}L'),
                  onPressed: () => controller.text = v.toString(),
                  backgroundColor: AppColors.infoLight,
                  labelStyle: const TextStyle(color: AppColors.info),
                );
              }).toList(),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          ElevatedButton(
            onPressed: () async {
              final liters = double.tryParse(controller.text);
              if (liters != null && liters > 0) {
                Navigator.pop(context);
                await _waterService.setGoal((liters * 1000).round());
                _loadData();
              }
            },
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.info,
                foregroundColor: AppColors.textInverse),
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  void _showTodayRecordsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.6),
        decoration: const BoxDecoration(
          color: AppColors.backgroundCard,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 12),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  const Icon(LucideIcons.droplets,
                      color: AppColors.info, size: 20),
                  const SizedBox(width: 8),
                  Text('今日饮水记录',
                      style: AppTextStyles.h6
                          .copyWith(fontWeight: FontWeight.w600)),
                  const Spacer(),
                  Text(
                    _summary?.formattedTotal ?? '0 ml',
                    style: AppTextStyles.bodyMedium.copyWith(
                        color: AppColors.info, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (_todayRecords.isEmpty)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Column(
                  children: [
                    Icon(LucideIcons.droplets,
                        size: 48, color: AppColors.textTertiary),
                    SizedBox(height: 12),
                    Text('暂无饮水记录',
                        style: TextStyle(color: AppColors.textTertiary)),
                  ],
                ),
              )
            else
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: _todayRecords.length,
                  itemBuilder: (context, index) {
                    final record = _todayRecords[index];
                    return Dismissible(
                      key: Key(record.id),
                      direction: DismissDirection.endToStart,
                      onDismissed: (_) async {
                        await _waterService.deleteWaterRecord(record.id);
                        _loadData();
                      },
                      background: Container(
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        color: AppColors.error,
                        child: const Icon(LucideIcons.trash2,
                            color: AppColors.textInverse),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: InkWell(
                          // V6 F5：点记录改归属（≤2 步：点记录 → 选成员）
                          onTap: () => _changeWaterAttribution(record),
                          borderRadius: BorderRadius.circular(8),
                          child: Row(
                            children: [
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                    color: AppColors.infoLight,
                                    borderRadius: BorderRadius.circular(8)),
                                child: const Icon(LucideIcons.droplet,
                                    color: AppColors.info, size: 18),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(record.formattedAmount,
                                        style: AppTextStyles.bodyMedium
                                            .copyWith(
                                                fontWeight:
                                                    FontWeight.w500)),
                                    // V6 T20/T13：归属标注（成员名 / 代记操作者）
                                    if (record.memberId != null &&
                                        _memberNames[record.memberId] !=
                                            null)
                                      Text(
                                        '记给 ${_memberNames[record.memberId]}',
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey[600],
                                        ),
                                      ),
                                    // 代记录溯源：显示记录人
                                    if (record.recordedByName != null &&
                                        record.recordedByName!.isNotEmpty)
                                      Text(
                                        '由${record.recordedByName}记录',
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey[500],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              Text(record.formattedTime,
                                  style: AppTextStyles.bodySmall),
                              const SizedBox(width: 4),
                              Icon(LucideIcons.chevronRight,
                                  size: 14, color: Colors.grey[400]),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // V6 T13：scope 变化时自动重拉（修复：饮水组件未随范围切换刷新）
    ref.listen<FamilyMembersState>(familyMembersProvider, (prev, next) {
      if (prev == null || prev.scope != next.scope) {
        _loadData();
      }
    });
    final summary = _summary;
    final progress = summary?.progress ?? 0.0;
    final totalMl = summary?.totalMl ?? 0;
    final goalMl = summary?.goalMl ?? 2000;
    final isGoalReached = summary?.isGoalReached ?? false;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _collapsed = !_collapsed),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: isGoalReached
              ? AppColors.successGradient
              : const LinearGradient(
                  colors: [AppColors.info, AppColors.infoLight],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: (isGoalReached ? AppColors.success : AppColors.info)
                  .withValues(alpha: 0.3),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(LucideIcons.droplets,
                    color: AppColors.textInverse, size: 22),
                const SizedBox(width: 8),
                Text('今日饮水',
                    style: AppTextStyles.bodyLarge.copyWith(
                        color: AppColors.textInverse,
                        fontWeight: FontWeight.w600)),
                if (widget.collapsible && _collapsed) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      '${_formatWaterWithUnit(totalMl)} / ${_formatWaterWithUnit(goalMl)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelMedium
                          .copyWith(color: AppColors.whiteWithOpacity(0.75)),
                    ),
                  ),
                ],
                const Spacer(),
                if (_todayRecords.isNotEmpty &&
                    !(widget.collapsible && _collapsed))
                  IconButton(
                    icon: const Icon(LucideIcons.undo2, size: 16),
                    color: AppColors.textInverse,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    tooltip: '撤回上一次记录',
                    onPressed: _undoLastRecord,
                  ),
                if (!(widget.collapsible && _collapsed))
                  GestureDetector(
                    behavior: HitTestBehavior.deferToChild,
                    onTap: _showGoalSettingDialog,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.whiteWithOpacity(0.2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(LucideIcons.target,
                              color: AppColors.textInverse, size: 12),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text('${_formatWater(goalMl)}L',
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.labelMedium.copyWith(
                                    color: AppColors.textInverse,
                                    fontWeight: FontWeight.w500)),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (widget.collapsible)
                  AnimatedRotation(
                    turns: _collapsed ? 0 : 0.5,
                    duration: const Duration(milliseconds: 200),
                    child: const Icon(LucideIcons.chevronDown,
                        color: AppColors.textInverse, size: 20),
                  ),
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeInOut,
              alignment: Alignment.topCenter,
              child: _collapsed
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _isLoading
                              ? const SizedBox(
                                  width: 110,
                                  height: 110,
                                  child: Center(
                                      child: CircularProgressIndicator(
                                          valueColor:
                                              AlwaysStoppedAnimation<Color>(
                                                  AppColors.textInverse))),
                                )
                              : GestureDetector(
                                  onTap: _showTodayRecordsSheet,
                                  child: AnimatedProgressCircle(
                                    progress: progress,
                                    size: 110,
                                    strokeWidth: 10,
                                    progressColor: AppColors.textInverse,
                                    backgroundColor:
                                        AppColors.whiteWithOpacity(0.25),
                                    showPulse: !isGoalReached,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                            totalMl >= 1000
                                                ? _formatWater(totalMl)
                                                : '$totalMl',
                                            style: AppTextStyles.numberLarge
                                                .copyWith(
                                                    color:
                                                        AppColors.textInverse)),
                                        Text(totalMl >= 1000 ? '升' : 'ml',
                                            style: AppTextStyles.bodySmall
                                                .copyWith(
                                                    color: AppColors
                                                        .whiteWithOpacity(
                                                            0.7))),
                                        const SizedBox(height: 4),
                                        Text(
                                          isGoalReached
                                              ? '✅ 已达标'
                                              : '还差 ${_formatWaterWithUnit(summary?.remainingMl ?? 0)}',
                                          style: AppTextStyles.labelSmall
                                              .copyWith(
                                                  color: AppColors
                                                      .whiteWithOpacity(0.7)),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              Expanded(
                                  child: _buildQuickAddButton('250ml', 250)),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: _buildQuickAddButton('500ml', 500)),
                              const SizedBox(width: 8),
                              Expanded(child: _buildCustomAddButton()),
                            ],
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickAddButton(String label, int amountMl) {
    return GestureDetector(
      onTap: () => _quickAdd(amountMl: amountMl),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.whiteWithOpacity(0.2),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.whiteWithOpacity(0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.plus,
                color: AppColors.textInverse, size: 14),
            const SizedBox(width: 4),
            Flexible(
              child: Text(label,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.labelMedium.copyWith(
                      color: AppColors.textInverse,
                      fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCustomAddButton() {
    return GestureDetector(
      onTap: _showCustomAmountDialog,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.whiteWithOpacity(0.15),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.whiteWithOpacity(0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.slidersHorizontal,
                color: AppColors.textInverse, size: 14),
            const SizedBox(width: 4),
            Flexible(
              child: Text('自定义',
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.labelMedium.copyWith(
                      color: AppColors.textInverse,
                      fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }

  /// 智能格式化水量：不足1L用ml，1L以上最多两位小数去尾部零
  String _formatWater(int ml) {
    if (ml < 1000) return '$ml';
    final liters = ml / 1000;
    return liters.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');
  }

  /// 格式化水量带单位
  String _formatWaterWithUnit(int ml) {
    if (ml < 1000) return '${ml}ml';
    return '${_formatWater(ml)}L';
  }
}
