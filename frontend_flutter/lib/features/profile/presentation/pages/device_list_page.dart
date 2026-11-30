import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import '../../../../core/services/api_service.dart';
import '../../../../core/themes/app_colors.dart';
import '../../../../shared/domain/models/family_member_model.dart';
import '../../../family/providers/family_members_provider.dart';
import 'device_binding_page.dart';

/// 设备管理页（V6 T25）：列表 + 详情按 device_type 分组渲染（不做两套页面）
///
/// - 列表：形态图标 / 名称 / 在线状态 / 当前成员 / 最后在线
/// - 详情：改名、绑定成员（时钟）/ 切换当前成员（小谷）、解绑、固件版本、最后在线
class DeviceListPage extends ConsumerStatefulWidget {
  const DeviceListPage({super.key});

  @override
  ConsumerState<DeviceListPage> createState() => _DeviceListPageState();
}

class _DeviceListPageState extends ConsumerState<DeviceListPage> {
  List<Map<String, dynamic>> _devices = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(familyMembersProvider.notifier).ensureLoaded();
    });
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await ApiService().dio.get('/device/list');
      final data = response.data;
      if (data is Map && data['success'] == true && data['data'] != null) {
        final devices = (data['data']['devices'] as List?)
                ?.map((e) => Map<String, dynamic>.from(e as Map))
                .toList() ??
            [];
        if (mounted) {
          setState(() {
            _devices = devices;
            _loading = false;
          });
        }
        return;
      }
      if (mounted) setState(() => _loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '加载失败: $e';
          _loading = false;
        });
      }
    }
  }

  String _memberName(int? memberId) {
    if (memberId == null) return '未指定';
    return ref.read(familyMembersProvider).byId(memberId)?.displayName ?? '已移除成员';
  }

  // ------------------------------------------------------------
  // 详情操作
  // ------------------------------------------------------------

  Future<void> _renameDevice(Map<String, dynamic> device) async {
    final ctrl = TextEditingController(text: device['name'] as String? ?? '');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('设备改名'),
        content: TextField(
          controller: ctrl,
          maxLength: 32,
          decoration: const InputDecoration(
            labelText: '设备名',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final resp = await ApiService().dio.post('/device/rename', data: {
        'device_id': device['device_id'],
        'name': ctrl.text.trim(),
      });
      final data = resp.data;
      if (data is Map && data['success'] == true && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已改名')));
        _load();
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(data['message']?.toString() ?? '改名失败')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('改名失败: $e')));
      }
    }
  }

  Future<void> _switchCurrentMember(Map<String, dynamic> device) async {
    final membersState = ref.read(familyMembersProvider);
    final active = membersState.activeMembers;
    if (active.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('还没有家庭成员，请先在"家庭成员"里添加')));
      return;
    }
    int? picked = device['current_member_id'] as int?;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('切换当前成员'),
          contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: active
                  .map((FamilyMember m) => ListTile(
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor:
                              AppColors.primary.withValues(alpha: 0.12),
                          child: Text(
                            m.displayName.characters.first,
                            style: const TextStyle(
                              fontSize: 13,
                              color: AppColors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        title: Text(m.displayName),
                        selected: picked == m.id,
                        onTap: () => setDialogState(() => picked = m.id),
                      ))
                  .toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: picked == null ? null : () => Navigator.pop(ctx, true),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || picked == null) return;
    try {
      final resp = await ApiService().dio.post('/device/set-current-member',
          data: {'device_id': device['device_id'], 'member_id': picked});
      final data = resp.data;
      if (data is Map && data['success'] == true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('已切给「${_memberName(picked)}」，设备将自动同步')));
        _load();
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(data['message']?.toString() ?? '切换失败')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('切换失败: $e')));
      }
    }
  }

  Future<void> _unbindDevice(Map<String, dynamic> device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('解绑「${device['name'] ?? '设备'}」？'),
        content: const Text('解绑后设备将停止工作，需要重新配对才能使用。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('解绑'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final resp = await ApiService().dio.post('/device/unbind',
          data: {'device_id': device['device_id']});
      final data = resp.data;
      if (data is Map && data['success'] == true && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('设备已解绑')));
        _load();
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(data['message']?.toString() ?? '解绑失败')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('解绑失败: $e')));
      }
    }
  }

  // ------------------------------------------------------------
  // UI
  // ------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: AppColors.backgroundSecondary,
      appBar: AppBar(title: const Text('我的设备')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const DeviceBindingPage()),
          );
          _load();
        },
        icon: const Icon(Icons.add),
        label: const Text('添加设备'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(_error!, style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 12),
                      FilledButton.tonal(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
                    children: [
                      if (_devices.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 64),
                          child: Column(
                            children: [
                              Icon(LucideIcons.cpu,
                                  size: 48,
                                  color: theme.colorScheme.onSurfaceVariant),
                              const SizedBox(height: 12),
                              Text(
                                '还没有绑定设备\n点击右下角"添加设备"开始配对',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ..._devices.map(_buildDeviceCard),
                    ],
                  ),
                ),
    );
  }

  Widget _buildDeviceCard(Map<String, dynamic> device) {
    final theme = Theme.of(context);
    final isClock = device['device_type'] == 'clock';
    final online = device['online'] == true;
    final lastSeen = device['last_seen_at'] as String?;
    final currentMemberId = device['current_member_id'] as int?;
    final lockedMemberId = device['locked_member_id'] as int?;

    // 归属显示：时钟=绑定（锁定）成员；机器人=当前成员
    final memberId = isClock ? lockedMemberId : currentMemberId;
    final memberLabel =
        isClock ? '绑定成员' : (currentMemberId != null ? '当前成员' : '当前成员');

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _showDeviceDetail(device),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: theme.colorScheme.primaryContainer,
                child: Icon(
                  isClock ? Icons.schedule : LucideIcons.bot,
                  color: theme.colorScheme.onPrimaryContainer,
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
                            device['name'] as String? ??
                                (isClock ? '健康时钟' : '小谷机器人'),
                            style: theme.textTheme.titleMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: online
                                ? AppColors.success.withValues(alpha: 0.12)
                                : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            online ? '在线' : '离线',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: online
                                  ? AppColors.success
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$memberLabel：${_memberName(memberId)}'
                      '${(lastSeen != null && !online) ? ' · 最后在线 $lastSeen' : ''}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Icon(LucideIcons.chevronRight,
                  size: 18, color: theme.colorScheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

  /// 详情（底部弹窗；同一页按 device_type 渲染不同分组，T25）
  void _showDeviceDetail(Map<String, dynamic> device) {
    final isClock = device['device_type'] == 'clock';
    showModalBottomSheet(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text(
                  device['name'] as String? ??
                      (isClock ? '健康时钟' : '小谷机器人'),
                  style: theme.textTheme.titleLarge,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  isClock ? '一人一机 · 绑定成员固定' : '一家一机 · 可切换当前成员',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              // 时钟分组：查看绑定成员
              if (isClock)
                ListTile(
                  leading: const Icon(Icons.person_outline),
                  title: const Text('绑定成员'),
                  subtitle: Text(_memberName(device['locked_member_id'] as int?)),
                )
              else
                // 机器人分组：切换当前成员
                ListTile(
                  leading: const Icon(Icons.swap_horiz),
                  title: const Text('切换当前成员'),
                  subtitle: Text('当前：${_memberName(device['current_member_id'] as int?)}'),
                  trailing: const Icon(LucideIcons.chevronRight, size: 18),
                  onTap: () {
                    Navigator.pop(ctx);
                    _switchCurrentMember(device);
                  },
                ),
              // T25 设置分组：同一页按形态渲染不同设置项（静态展示，设备端本地配置）
              _buildSettingsGroup(theme, isClock),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('改名'),
                trailing: const Icon(LucideIcons.chevronRight, size: 18),
                onTap: () {
                  Navigator.pop(ctx);
                  _renameDevice(device);
                },
              ),
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('固件版本'),
                subtitle: Text(device['firmware_version'] as String? ?? '未知'),
              ),
              ListTile(
                leading: const Icon(Icons.access_time),
                title: const Text('最后在线'),
                subtitle: Text(device['last_seen_at'] as String? ?? '从未上线'),
              ),
              // T25 最近记录溯源：该设备上报的饮食/饮水记录
              ListTile(
                leading: const Icon(Icons.receipt_long_outlined),
                title: const Text('最近记录'),
                subtitle: const Text('查看这台设备上报的饮食与饮水记录'),
                trailing: const Icon(LucideIcons.chevronRight, size: 18),
                onTap: () {
                  Navigator.pop(ctx);
                  _showRecentRecords(device);
                },
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(Icons.link_off, color: AppColors.error),
                title: Text('解绑设备', style: TextStyle(color: AppColors.error)),
                onTap: () {
                  Navigator.pop(ctx);
                  _unbindDevice(device);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  /// T25 设置分组（同一页按形态渲染，不做两套页面）。
  /// 设置下发契约未定义，暂为静态展示（说明在设备端配置）。
  Widget _buildSettingsGroup(ThemeData theme, bool isClock) {
    final rows = isClock
        ? const [
            (Icons.photo_camera_outlined, '拍照开关', '开'),
            (Icons.volume_up_outlined, '播报时段', '07:30 / 12:00 / 18:00'),
          ]
        : const [
            (Icons.mic_none, '唤醒词开关', '开'),
            (Icons.tune, '灵敏度', '标准'),
            (Icons.graphic_eq, '音色', '默认'),
            (Icons.volume_up_outlined, '音量', '中'),
            (Icons.notifications_active_outlined, '允许打断', '开'),
          ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              Text(isClock ? '时钟设置' : '机器人设置',
                  style: theme.textTheme.labelLarge),
              const SizedBox(width: 8),
              Text('在设备端配置',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  )),
            ],
          ),
        ),
        ...rows.map(
          (r) => ListTile(
            leading: Icon(r.$1),
            title: Text(r.$2),
            trailing: Text(
              r.$3,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }

  /// T25 最近记录溯源：该设备上报的饮食（device_id 列存 device_key）与饮水记录
  Future<void> _showRecentRecords(Map<String, dynamic> device) async {
    final int deviceId = device['device_id'] as int;
    List<Map<String, dynamic>> foodRecords = [];
    List<Map<String, dynamic>> waterRecords = [];
    String? error;
    try {
      final results = await Future.wait([
        ApiService().dio.get('/foods/records',
            queryParameters: {'device_id': deviceId, 'page_size': 10}),
        ApiService().dio.get('/water/records',
            queryParameters: {'device_id': deviceId, 'limit': 10}),
      ]);
      final foodData = results[0].data;
      final waterData = results[1].data;
      if (foodData is Map && foodData['success'] == true) {
        foodRecords = (foodData['data']['records'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
      if (waterData is Map && waterData['success'] == true) {
        waterRecords = (waterData['data'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
    } catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return SafeArea(
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '「${device['name'] ?? '设备'}」最近记录',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text('加载失败: $error',
                        style: const TextStyle(color: AppColors.error)),
                  )
                else if (foodRecords.isEmpty && waterRecords.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(32),
                    child: Text('这台设备还没有上报过记录'),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 16),
                      children: [
                        ...foodRecords.map((r) => ListTile(
                              leading: const Icon(
                                  LucideIcons.utensils, size: 20),
                              title: Text(
                                  r['food_name']?.toString() ?? '未命名食物'),
                              subtitle: Text(
                                  r['record_date']?.toString() ?? ''),
                              trailing: Text(
                                  r['attributed_by'] == 'manual'
                                      ? '手动纠错'
                                      : '设备上报',
                                  style: theme.textTheme.labelSmall),
                            )),
                        ...waterRecords.map((r) => ListTile(
                              leading:
                                  const Icon(Icons.water_drop, size: 20),
                              title: Text(
                                  '饮水 ${r['amount_ml'] ?? '-'} ml'),
                              subtitle: Text(
                                  r['record_time']?.toString() ?? ''),
                              trailing: Text(
                                  r['attributed_by'] == 'manual'
                                      ? '手动纠错'
                                      : '设备上报',
                                  style: theme.textTheme.labelSmall),
                            )),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
