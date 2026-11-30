import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import '../../../../core/themes/app_colors.dart';
import '../../../../core/themes/app_text_styles.dart';
import '../../../../core/services/api_service.dart';
import '../../../../services/food_service.dart';
import '../../../../services/goal_tracking_service.dart';
import '../../../../services/saved_meal_service.dart';
import '../../../../shared/presentation/widgets/daily_calorie_ring.dart';
import '../../../../shared/presentation/widgets/water_intake_widget.dart';
import '../../../profile/presentation/providers/profile_provider.dart';
import '../../../../shared/domain/models/food_model.dart';
import '../../../../shared/presentation/widgets/food_image_preview.dart';
import '../../../home/presentation/widgets/food_record_modal.dart';
import '../../../camera/presentation/pages/camera_page.dart';
import '../../../home/presentation/pages/text_describe_page.dart';
import '../../../saved_meals/presentation/pages/saved_meals_page.dart';
import '../../../../shared/domain/models/saved_meal_model.dart';
import '../../../family/providers/family_members_provider.dart';
import '../../../../services/family_member_service.dart';
import '../../../family/presentation/widgets/member_scope_switcher.dart';

class HistoryPage extends ConsumerStatefulWidget {
  /// 卡片跳转携带的上下文日期（PRD 4.8）：直接定位到该日期，而不是停在列表顶部
  final DateTime? initialDate;

  const HistoryPage({super.key, this.initialDate});

  @override
  ConsumerState<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends ConsumerState<HistoryPage> {
  final FoodService _foodService = FoodService();
  final ApiService _apiService = ApiService();
  final GoalTrackingService _goalTrackingService = GoalTrackingService();
  late DateTime _selectedDate = widget.initialDate ?? DateTime.now();
  bool _isLoading = true;
  List<FoodRecord> _records = [];
  /// 所选日期的营养汇总（当日概览卡用）
  DailyNutritionSummary? _dailySummary;
  double _targetCalories = 2000.0;
  String _searchQuery = '';
  bool _showSearch = false;
  int? _activeMealFilter;
  final TextEditingController _searchController = TextEditingController();
  double? _pendingCostAmount;
  String? _pendingCostSource;

  List<String> _availableCategories = [
    '主食',
    '蔬菜',
    '肉类',
    '汤类',
    '小食',
    '饮品',
    '甜品',
    '其他'
  ];
  List<String> _availableTags = [
    '健康',
    '减脂',
    '增肌',
    '高蛋白',
    '低脂',
    '低糖',
    '高纤维',
    '素食',
    '快手菜'
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(familyMembersProvider.notifier).ensureLoaded();
    });
    _loadRecords();
    _fetchCategories();
    _fetchTags();
    _loadTargetCalories();
  }

  /// 热量目标口径与首页/健康页一致：用户设置值优先，未设置时取系统计算值
  Future<void> _loadTargetCalories() async {
    try {
      final profile = await ref
          .read(userProfileProvider.notifier)
          .loadUserProfileAndGet();
      var target = (profile?.targetCalories ?? 0).toDouble();
      if (target <= 0) {
        final goalResult = await _goalTrackingService.getDailyStatus();
        final targets =
            goalResult.data?['daily_targets'] as Map<String, dynamic>?;
        target = (targets?['calories'] as num?)?.toDouble() ?? 0;
      }
      if (mounted && target > 0) {
        setState(() => _targetCalories = target);
      }
    } catch (_) {
      // 取不到就沿用默认目标，不阻塞记录列表
    }
  }

  Future<void> _fetchCategories() async {
    try {
      final response = await _apiService.get('/foods/categories');
      if (response.success && response.data != null) {
        final items = response.data['items'] as List<dynamic>?;
        if (items != null && mounted) {
          setState(() {
            _availableCategories = items.cast<String>();
          });
        }
      }
    } catch (_) {
      // Silently fallback to hardcoded data
    }
  }

  Future<void> _fetchTags() async {
    try {
      // Note: these are display-only food tags, not source tags
      // The API response format is {'items': ['tag1', 'tag2', ...]}
      final response = await _apiService.get('/foods/categories');
      if (response.success && response.data != null) {
        final items = response.data['items'] as List<dynamic>?;
        if (items != null && mounted) {
          setState(() {
            _availableTags = items.cast<String>();
          });
        }
      }
    } catch (_) {
      // Silently fallback to hardcoded data
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<FoodRecord> get _filteredRecords {
    var records = _records;
    if (_searchQuery.isNotEmpty) {
      records = records
          .where((r) =>
              (r.foodName ?? '')
                  .toLowerCase()
                  .contains(_searchQuery.toLowerCase()) ||
              (r.description ?? '')
                  .toLowerCase()
                  .contains(_searchQuery.toLowerCase()))
          .toList();
    }
    if (_activeMealFilter != null) {
      records = records.where((r) => r.mealType == _activeMealFilter).toList();
    }
    return records;
  }

  Future<void> _loadRecords() async {
    setState(() {
      _isLoading = true;
      _dailySummary = null; // 换日期先清空，避免概览卡残留上一天的汇总
    });

    try {
      final dateString =
          '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}';
      // 先清除缓存，确保与首页数据同步
      await _foodService.invalidateRecordsCache(dateString);
      // V6 T13：按归属范围过滤（切换器变化时走 _onMemberScopeChanged 重拉）
      final memberFilter =
          ref.read(familyMembersProvider).scope.queryMemberId;
      // 与记录列表并发拉取当日汇总（口径同首页：只统计已分析记录）
      final summaryFuture = _foodService.getDailyNutritionSummary(dateString,
          intMemberIdFilter: memberFilter);
      print('📋 历史页面加载记录: date=$dateString');
      final result = await _foodService.getFoodRecordsByDay(
        dateString,
        memberIdFilter: memberFilter,
      );

      print(
          '📋 加载结果: success=${result.success}, message=${result.message}, dataNull=${result.data == null}');
      if (result.success && result.data != null) {
        print('📋 记录数量: ${result.data!.length}');
        for (int i = 0; i < result.data!.length; i++) {
          final r = result.data![i];
          print(
              '📋 记录[$i]: id=${r.id}, foodName=${r.foodName}, nutritionDetail=${r.nutritionDetail != null}');
        }
        setState(() {
          _records = result.data!;
        });
      } else {
        print('📋 加载失败: ${result.message}');
      }

      final summaryResult = await summaryFuture;
      if (summaryResult.success && summaryResult.data != null) {
        _dailySummary = summaryResult.data;
      }
    } catch (e, stackTrace) {
      print('📋 加载食物记录异常: $e');
      print('📋 堆栈: $stackTrace');
    } finally {
      setState(() {
        _isLoading = false;
      });
    }
  }

  /// V6 T13：归属范围切换 → 只重拉数据，不换页面结构（§7.3）
  Future<void> _onMemberScopeChanged() async {
    final dateString =
        '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}';
    await _foodService.invalidateRecordsCache(dateString);
    if (mounted) await _loadRecords();
  }

  @override
  Widget build(BuildContext context) {
    // V6 T13：切换器变化（含跨页共享的 scope）→ 重拉记录
    ref.listen<FamilyMembersState>(familyMembersProvider, (prev, next) {
      if (prev != null && prev.scope != next.scope) {
        _onMemberScopeChanged();
      }
    });
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: _showSearch
          ? AppBar(
              title: TextField(
                controller: _searchController,
                autofocus: true,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  hintText: '搜索食物名称...',
                  border: InputBorder.none,
                  hintStyle: TextStyle(color: AppColors.textSecondary),
                ),
                onChanged: (value) {
                  setState(() {
                    _searchQuery = value;
                  });
                },
              ),
              actions: [
                IconButton(
                  icon: const Icon(LucideIcons.x),
                  onPressed: () {
                    setState(() {
                      _showSearch = false;
                      _searchQuery = '';
                      _searchController.clear();
                    });
                  },
                ),
              ],
            )
          : AppBar(
              title: _activeMealFilter != null
                  ? Text(_getMealName(_activeMealFilter!))
                  : const Text('饮食记录'),
              actions: [
                IconButton(
                  icon: const Icon(LucideIcons.search),
                  onPressed: () {
                    setState(() {
                      _showSearch = true;
                    });
                  },
                ),
                IconButton(
                  icon: Icon(
                    _activeMealFilter != null
                        ? LucideIcons.filterX
                        : LucideIcons.filter,
                    color: _activeMealFilter != null ? AppColors.primary : null,
                  ),
                  onPressed: () => _showFilterSheet(),
                ),
              ],
            ),
      body: Column(
        children: [
          // V6 T13：记录归属范围切换器（无成员账号自动隐藏）
          const MemberScopeSwitcher(),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 日期选择器
            GestureDetector(
              onTap: () => _selectDate(),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [AppColors.backgroundSecondary, Colors.white],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primary.withValues(alpha: 0.1),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.1),
                    width: 1,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(
                        LucideIcons.calendar,
                        color: AppColors.primary,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      _getDateDisplayText(),
                      style: AppTextStyles.bodyMedium.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    const Icon(
                      LucideIcons.chevronDown,
                      color: AppColors.textSecondary,
                      size: 20,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // 当日概览（热量环 + 饮水，随日期切换）+ 记录列表
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : RefreshIndicator(
                      onRefresh: _loadRecords,
                      child: ListView(
                        children: [
                          _buildDailyOverview(),
                          if (_filteredRecords.isEmpty)
                            _buildEmptyRecords()
                          else
                            ..._buildMealSections(),
                        ],
                      ),
                    ),
            ),
          ],
            ),
          ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showFoodRecordModal(_getMealNameForNow()),
        child: const Icon(LucideIcons.plus),
      ),
    );
  }

  /// 当日概览：热量环 + 饮水打卡，数据随 [ _selectedDate ] 走
  ///
  /// 旧首页（数据看板）精简后融入这里：切到哪天就看哪天的热量与饮水，
  /// 比旧首页只能看「今天」更贴合记录页的用法。
  Widget _buildDailyOverview() {
    final now = DateTime.now();
    final isToday = _selectedDate.year == now.year &&
        _selectedDate.month == now.month &&
        _selectedDate.day == now.day;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.backgroundCard,
            borderRadius: BorderRadius.circular(20),
            boxShadow: AppColors.cardShadow,
          ),
          child: DailyCalorieRing(
            currentCalories: _dailySummary?.totalCalories ?? 0.0,
            targetCalories: _targetCalories,
            title: isToday ? '今日热量' : '当日热量',
            caption: '目标 ${_targetCalories.round()} kcal',
          ),
        ),
        const SizedBox(height: 12),
        WaterIntakeWidget(
          selectedDate: _selectedDate,
          collapsible: true,
          initiallyCollapsed: true,
          resolveRecordMember: _resolveWaterRecordMember,
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _buildEmptyRecords() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          const Icon(
            LucideIcons.calendar,
            size: 48,
            color: AppColors.textTertiary,
          ),
          const SizedBox(height: 16),
          Text(
            _searchQuery.isNotEmpty || _activeMealFilter != null
                ? '没有匹配的记录'
                : '该日期暂无记录',
            style: const TextStyle(
              color: AppColors.textTertiary,
              fontSize: 16,
            ),
          ),
        ],
      ),
    );
  }

  String _getDateDisplayText() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final selectedDay =
        DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day);

    if (selectedDay == today) {
      return '今天 - ${_selectedDate.year}年${_selectedDate.month}月${_selectedDate.day}日';
    } else if (selectedDay == today.subtract(const Duration(days: 1))) {
      return '昨天 - ${_selectedDate.year}年${_selectedDate.month}月${_selectedDate.day}日';
    } else {
      return '${_selectedDate.year}年${_selectedDate.month}月${_selectedDate.day}日';
    }
  }

  String _getMealNameForNow() {
    // 口径与后端 record_food._infer_meal_type 一致（PRD 4.7 时间归属）
    final hour = DateTime.now().hour;
    if (hour >= 5 && hour < 10) return '早餐';
    if (hour >= 10 && hour < 15) return '午餐';
    if (hour >= 15 && hour < 17) return '加餐';
    if (hour >= 17 && hour < 21) return '晚餐';
    return '夜宵';
  }

  void _showFilterSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '按餐次筛选',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _buildFilterChip(null, '全部'),
                    _buildFilterChip(1, '早餐'),
                    _buildFilterChip(2, '午餐'),
                    _buildFilterChip(4, '加餐'),
                    _buildFilterChip(3, '晚餐'),
                    _buildFilterChip(5, '夜宵'),
                  ],
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildFilterChip(int? mealType, String label) {
    final isSelected = _activeMealFilter == mealType;
    return GestureDetector(
      onTap: () {
        Navigator.pop(context);
        setState(() {
          _activeMealFilter = mealType;
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primary.withValues(alpha: 0.15)
              : AppColors.backgroundSecondary,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? AppColors.primary : AppColors.divider,
            width: 1.5,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? AppColors.primary : AppColors.textSecondary,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
            fontSize: 14,
          ),
        ),
      ),
    );
  }

  void _showFoodRecordModal(String mealName) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => FoodRecordModal(
        mealName: mealName,
        onRecordMethod: (method, {double? cost, String? sourceTag}) {
          Navigator.pop(context);
          _pendingCostAmount = cost;
          _pendingCostSource = sourceTag;
          _handleRecordMethod(method, mealName);
        },
      ),
    );
  }

  void _handleRecordMethod(String method, String mealName) {
    final mealType = _getMealTypeFromName(mealName);
    _showTimePicker(method, mealName, mealType);
  }

  Future<void> _showTimePicker(
      String method, String mealName, int mealType) async {
    final now = DateTime.now();
    final initialTime = TimeOfDay(hour: now.hour, minute: now.minute);

    final picked = await showTimePicker(
      context: context,
      initialTime: initialTime,
      helpText: '选择用餐时间',
      cancelText: '取消',
      confirmText: '确定',
    );

    if (picked != null && mounted) {
      final selectedTime = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        picked.hour,
        picked.minute,
      );
      _executeRecordMethod(
          method, mealName, mealType, selectedTime.toIso8601String());
    }
  }

  Future<void> _executeRecordMethod(
      String method, String mealName, int mealType,
      [String? recordTime]) async {
    final dateStr =
        '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}';
    switch (method) {
      case 'ai_scan':
        Navigator.push(
            context,
            MaterialPageRoute(
                builder: (context) => CameraPage(
                    mealName: mealName,
                    mealType: mealType,
                    recordDate: dateStr,
                    recordTime: recordTime,
                    costAmount: _pendingCostAmount,
                    costSource: _pendingCostSource))).then((_) {
          _pendingCostAmount = null;
          _pendingCostSource = null;
          _loadRecords();
        });
        break;
      case 'text_describe':
        Navigator.push(
            context,
            MaterialPageRoute(
                builder: (context) => TextDescribePage(
                    mealName: mealName,
                    mealType: mealType,
                    recordDate: dateStr,
                    recordTime: recordTime,
                    costAmount: _pendingCostAmount,
                    costSource: _pendingCostSource))).then((result) {
          _pendingCostAmount = null;
          _pendingCostSource = null;
          if (result == true) _loadRecords();
        });
        break;
      case 'voice_record':
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('语音记录功能即将推出，敬请期待'),
            backgroundColor: AppColors.warning,
          ),
        );
        break;
      case 'saved_meals':
        _navigateToSavedMeals(mealName, mealType, recordTime);
        break;
    }
  }

  int _getMealTypeFromName(String name) {
    switch (name) {
      case '早餐':
        return 1;
      case '午餐':
        return 2;
      case '晚餐':
        return 3;
      case '加餐':
        return 4;
      case '夜宵':
        return 5;
      default:
        return 4;
    }
  }

  Future<void> _navigateToSavedMeals(String mealName, int mealType,
      [String? recordTime]) async {
    final meal =
        await Navigator.of(context, rootNavigator: true).push<SavedMeal>(
      MaterialPageRoute(builder: (_) => const SavedMealsPage()),
    );
    if (meal != null && mounted) {
      _createFoodRecordFromSavedMeal(meal, mealName, mealType, recordTime);
    }
  }

  Future<void> _createFoodRecordFromSavedMeal(
      SavedMeal meal, String mealName, int mealType,
      [String? recordTime]) async {
    try {
      final dateStr =
          '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}';

      final record = FoodRecordCreate(
        recordDate: dateStr,
        recordTime: recordTime ?? DateTime.now().toIso8601String(),
        mealType: mealType,
        foodName: meal.mealName,
        description: meal.description,
        imageUrl: meal.imageUrl,
        recordingMethod: 4,
        cost: _pendingCostAmount,
        sourceTag: _pendingCostSource,
      );

      final result = await _foodService.createFoodRecord(record);
      if (result.success && result.data != null) {
        if (meal.nutrition != null) {
          try {
            await _foodService.addNutritionDetail(
              result.data!.id,
              NutritionDetailCreate(
                calories: meal.nutrition!.calories,
                protein: meal.nutrition!.protein,
                fat: meal.nutrition!.fat,
                carbohydrates: meal.nutrition!.carbohydrates,
                dietaryFiber: meal.nutrition!.dietaryFiber,
                sugar: meal.nutrition!.sugar,
                sodium: meal.nutrition!.sodium,
                cholesterol: meal.nutrition!.cholesterol,
                analysisMethod: 'saved_meal',
              ),
            );
          } catch (_) {
            // 营养详情添加失败不影响主流程
          }
        }

        _pendingCostAmount = null;
        _pendingCostSource = null;

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('${meal.mealName} 已记录到$mealName'),
              backgroundColor: AppColors.success,
            ),
          );
        }
        await _foodService.invalidateRecordsCache(dateStr);
        _loadRecords();
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('记录失败: ${result.message}'),
              backgroundColor: AppColors.error,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('记录失败: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<void> _selectDate() async {
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );

    if (pickedDate != null && pickedDate != _selectedDate) {
      setState(() {
        _selectedDate = pickedDate;
      });
      _loadRecords();
    }
  }

  List<Widget> _buildMealSections() {
    final records = _filteredRecords;
    final Map<int, List<FoodRecord>> mealGroups = {};
    for (final record in records) {
      if (!mealGroups.containsKey(record.mealType)) {
        mealGroups[record.mealType] = [];
      }
      mealGroups[record.mealType]!.add(record);
    }

    final List<Widget> sections = [];
    final mealTypes = [1, 2, 3, 4, 5]; // 早餐、午餐、晚餐、加餐、夜宵（后端 meal_type 1-5）

    for (final mealType in mealTypes) {
      if (mealGroups.containsKey(mealType)) {
        final records = mealGroups[mealType]!;
        final widgets =
            records.map((record) => _buildFoodItemFromRecord(record)).toList();

        sections.add(_buildMealSection(
            _getMealName(mealType), _getMealColor(mealType), widgets));
        sections.add(const SizedBox(height: 16));
      }
    }

    return sections;
  }

  String _getMealName(int mealType) {
    switch (mealType) {
      case 1:
        return '早餐';
      case 2:
        return '午餐';
      case 3:
        return '晚餐';
      case 4:
        return '加餐';
      case 5:
        return '夜宵';
      default:
        return '其他';
    }
  }

  Color _getMealColor(int mealType) {
    switch (mealType) {
      case 1:
        return AppColors.breakfastColor;
      case 2:
        return AppColors.lunchColor;
      case 3:
        return AppColors.dinnerColor;
      case 4:
        return AppColors.snackColor;
      case 5:
        // 夜宵紫，与选餐次页（meal_selection_page）一致
        return const Color(0xFF6B46C1);
      default:
        return AppColors.primary;
    }
  }

  Widget _buildFoodItemFromRecord(FoodRecord record) {
    // 优先使用 nutritionDetail（数据库真实营养数据），其次 analysisResult
    final calories = record.nutritionDetail?.calories ??
        record.analysisResult?.nutritionFacts?.totalCalories ??
        0.0;
    final shortComment = record.analysisResult?.shortComment ?? '';
    String time = '';

    // 优先使用 recordTime（用户选择的用餐时间），其次用 createdAt
    final timeStr = record.recordTime ?? record.createdAt;
    if (timeStr.isNotEmpty) {
      try {
        final dateTime = DateTime.parse(timeStr);
        time =
            '${dateTime.hour.toString().padLeft(2, '0')}:${dateTime.minute.toString().padLeft(2, '0')}';
      } catch (e) {
        if (timeStr.length > 16) {
          time = timeStr.substring(11, 16);
        } else {
          time = timeStr;
        }
      }
    }

    return _buildFoodItem(
      record.foodName ?? '未命名食物',
      record.description ?? '',
      '${calories.round()} kcal',
      time,
      record.imageUrl,
      record,
      shortComment,
    );
  }

  /// V6 T20：归属标注文案
  /// - 成员记录 → "奶奶"；代记（manual/app 操作）→ "由 XX 代记"
  /// - 本人记录 → null（不显示，A8 界面与现状一致）
  String? _buildAttributionLabel(FoodRecord? record) {
    if (record == null) return null;
    final membersState = ref.read(familyMembersProvider);
    final memberName =
        record.memberId != null ? membersState.byId(record.memberId!)?.displayName : null;
    if (memberName != null) {
      final recordedBy = record.recordedBy;
      if (recordedBy != null && recordedBy.isNotEmpty) {
        return '$memberName（由 $recordedBy 代记）';
      }
      return memberName;
    }
    // 成员名为空但带代记操作者（本人记录被代记的场景）
    final recordedBy = record.recordedBy;
    if (recordedBy != null && recordedBy.isNotEmpty) {
      return '由 $recordedBy 代记';
    }
    return null;
  }

  /// V6 T13：饮水记录归属解析（WaterIntakeWidget 记录前回调）
  /// 返回 0=本人；>0=成员 id；null=取消本次记录
  Future<int?> _resolveWaterRecordMember() async {
    final membersState = ref.read(familyMembersProvider);
    if (membersState.hasNoMembers) return 0;
    if (membersState.scope.kind == MemberScopeKind.member) {
      final id = membersState.scope.memberId;
      if (id != null) {
        ref.read(familyMembersProvider.notifier).setLastRecordMember(id);
      }
      return id;
    }
    if (membersState.scope.isFamily) {
      // 全家只读，不能作为记录对象 → 强制选人（默认上次那位）
      final active = membersState.activeMembers;
      int? picked = membersState.lastRecordMemberId;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('记给谁？'),
            contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
            content: SizedBox(
              width: double.maxFinite,
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: const Text('记给我自己'),
                    selected: picked == 0,
                    onTap: () => setDialogState(() => picked = 0),
                  ),
                  ...active.map((m) => ListTile(
                        leading: const Icon(Icons.person),
                        title: Text(m.displayName),
                        selected: picked == m.id,
                        onTap: () => setDialogState(() => picked = m.id),
                      )),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed:
                    picked == null ? null : () => Navigator.pop(ctx, true),
                child: const Text('确定'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true || !mounted) return null;
      final pickedId = picked;
      if (pickedId != null && pickedId > 0) {
        ref.read(familyMembersProvider.notifier).setLastRecordMember(pickedId);
      }
      return pickedId;
    }
    return 0;
  }

  /// V6 A6：详情弹窗"归属成员"行（可点"修改"进入成员选择，≤2 步完成纠错）
  Widget _buildAttributionEditRow(
      FoodRecord record, String? attrMemberName, VoidCallback onEdit) {
    final current = attrMemberName ?? '本人';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              '归属成员',
              style: AppTextStyles.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              current,
              style: AppTextStyles.bodyMedium.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          GestureDetector(
            onTap: onEdit,
            behavior: HitTestBehavior.opaque,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '修改',
                  style: AppTextStyles.bodyMedium.copyWith(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  LucideIcons.chevronRight,
                  size: 14,
                  color: AppColors.primary,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// V6 A6（第 2 步）：成员选择 → 调 C7 attribution/change（attributed_by=manual）
  Future<void> _showAttributionPicker(
    FoodRecord record, {
    String? currentName,
    required void Function(String? name, int? memberId) onDone,
  }) async {
    final membersState = ref.read(familyMembersProvider);
    final members = membersState.activeMembers;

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
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 20, vertical: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '选择归属成员',
                    style: AppTextStyles.h6
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              // 本人选项（member_id 空）+ 成员列表：V6 成员较多时防底部溢出
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        leading: const Icon(LucideIcons.user),
                        title: const Text('本人'),
                        trailing: currentName == null
                            ? const Icon(Icons.check,
                                color: AppColors.primary, size: 18)
                            : null,
                        onTap: () => Navigator.pop(
                            sheetCtx, {'member_id': null, 'name': null}),
                      ),
                      ...members.map(
                        (m) => ListTile(
                          leading: const Icon(LucideIcons.users),
                          title: Text(m.displayName),
                          trailing: m.displayName == currentName
                              ? const Icon(Icons.check,
                                  color: AppColors.primary, size: 18)
                              : null,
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
    final newName = picked['name'] as String?;
    if (newMemberId == record.memberId &&
        (newMemberId != null) == (record.memberId != null)) {
      return; // 未变化
    }

    final resp = await FamilyMemberService().changeRecordAttribution(
      recordType: 'food',
      recordId: record.id,
      memberId: newMemberId,
    );
    if (!mounted) return;
    if (resp.isSuccess) {
      onDone(newName, newMemberId);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                newMemberId == null ? '已改为本人' : '已改为 ${newName ?? '成员'}')),
      );
      // 重拉列表，卡片归属标注同步更新
      await _loadRecords();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('修改失败: ${resp.message}')),
      );
    }
  }

  Widget _buildMealSection(String title, Color color, List<Widget> foods) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.cardBackground,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          const BoxShadow(
            color: AppColors.shadow,
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
          BoxShadow(
            color: color.withValues(alpha: 0.05),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 餐次标题
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  color.withValues(alpha: 0.1),
                  color.withValues(alpha: 0.05)
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(20),
                topRight: Radius.circular(20),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [color, color.withValues(alpha: 0.7)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: color.withValues(alpha: 0.3),
                        blurRadius: 4,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  title,
                  style: AppTextStyles.bodyLarge.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: () => _showFoodRecordModal(title),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Icon(
                      LucideIcons.plus,
                      color: color,
                      size: 16,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 食物列表
          ...foods,
        ],
      ),
    );
  }

  Widget _buildFoodItem(
      String name, String amount, String calories, String time,
      [String? imageUrl, FoodRecord? record, String shortComment = '']) {
    return InkWell(
      onTap: record != null ? () => _showFoodDetailModal(record) : null,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: AppColors.divider.withValues(alpha: 0.5),
              width: 1,
            ),
          ),
        ),
        child: Row(
          children: [
            // 食物图片预览
            if (imageUrl != null && imageUrl.isNotEmpty && record != null)
              Container(
                width: 60,
                height: 60,
                margin: const EdgeInsets.only(right: 16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: AppColors.backgroundSecondary,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: FoodImagePreview(
                    foodRecord: record,
                    width: 60,
                    height: 60,
                    fit: BoxFit.cover,
                    showFullScreen: false,
                    showLoadingIndicator: false,
                  ),
                ),
              )
            else
              Container(
                width: 60,
                height: 60,
                margin: const EdgeInsets.only(right: 16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: AppColors.backgroundSecondary,
                ),
                child: const Icon(
                  LucideIcons.utensils,
                  color: AppColors.textTertiary,
                  size: 24,
                ),
              ),

            // 食物信息
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: AppTextStyles.bodyLarge.copyWith(
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  if (shortComment.isNotEmpty)
                    Text(
                      shortComment,
                      style: AppTextStyles.bodySmall.copyWith(
                        color: const Color(0xFF2BAF74),
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  if (amount.isNotEmpty && shortComment.isNotEmpty)
                    const SizedBox(height: 4),
                  if (amount.isNotEmpty)
                    Text(
                      amount,
                      style: AppTextStyles.bodySmall.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w400,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  // V6 T20：归属标注（成员名 / 代记操作者）；本人记录不显示（A8 界面不变）
                  if (_buildAttributionLabel(record) != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      _buildAttributionLabel(record)!,
                      style: AppTextStyles.bodySmall.copyWith(
                        color: AppColors.textTertiary,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),

            // 卡路里和时间
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    calories,
                    style: AppTextStyles.bodyMedium.copyWith(
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary,
                    ),
                  ),
                ),
                // 消费金额
                if (record != null &&
                    record.cost != null &&
                    record.cost! > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    '¥${record.cost!.toStringAsFixed(1)}',
                    style: AppTextStyles.bodySmall.copyWith(
                      color: const Color(0xFFF57F17),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  time,
                  style: AppTextStyles.bodySmall.copyWith(
                    color: AppColors.textTertiary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),

            // 更多操作
            if (record != null) ...[
              const SizedBox(width: 12),
              PopupMenuButton<String>(
                onSelected: (action) => _handleFoodAction(record, action),
                icon: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: AppColors.backgroundSecondary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Icon(
                    LucideIcons.moreVertical,
                    color: AppColors.textTertiary,
                    size: 16,
                  ),
                ),
                itemBuilder: (context) => [
                  const PopupMenuItem(
                    value: 'view',
                    child: Row(
                      children: [
                        Icon(LucideIcons.eye, size: 16),
                        SizedBox(width: 8),
                        Text('查看详情'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'edit',
                    child: Row(
                      children: [
                        Icon(LucideIcons.edit, size: 16),
                        SizedBox(width: 8),
                        Text('编辑'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: Row(
                      children: [
                        Icon(
                          LucideIcons.trash2,
                          size: 16,
                          color: Colors.red,
                        ),
                        SizedBox(width: 8),
                        Text(
                          '删除',
                          style: TextStyle(color: Colors.red),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 显示食物详情模态框
  void _showFoodDetailModal(FoodRecord record) async {
    // 预加载收藏状态，避免弹窗内 setState 导致图片闪烁
    final savedMealService = SavedMealService();
    bool isSaved = false;
    int? savedMealId;

    // V6 A6：归属展示/纠错的弹窗内本地状态（FoodRecord 字段 final 不可变）
    String? attrMemberName = record.memberId != null
        ? ref.read(familyMembersProvider).byId(record.memberId!)?.displayName
        : null;

    final mealsResult = await savedMealService.getSavedMeals();
    if (mealsResult.success && mealsResult.data != null) {
      final matched = mealsResult.data!.where(
        (m) => m.mealName == (record.foodName ?? ''),
      );
      isSaved = matched.isNotEmpty;
      savedMealId = matched.isNotEmpty ? matched.first.id : null;
    }

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          return Container(
            height: MediaQuery.of(context).size.height * 0.7,
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(20),
                topRight: Radius.circular(20),
              ),
            ),
            child: Column(
              children: [
                // 顶部拖拽指示器
                Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(top: 12),
                  decoration: BoxDecoration(
                    color: AppColors.divider,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),

                // 标题栏
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Text(
                        '食物详情',
                        style: AppTextStyles.h5.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(LucideIcons.x),
                      ),
                    ],
                  ),
                ),

                // 详情内容
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 食物图片
                        if (record.imageUrl != null &&
                            record.imageUrl!.isNotEmpty)
                          Container(
                            width: double.infinity,
                            height: 200,
                            margin: const EdgeInsets.only(bottom: 20),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: AppColors.backgroundSecondary,
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: FoodImagePreview(
                                foodRecord: record,
                                showFullScreen: true,
                              ),
                            ),
                          ),

                        // 基本信息
                        _buildDetailSection('基本信息', [
                          _buildDetailRow('食物名称', record.foodName ?? '未命名食物'),
                          if (record.description != null &&
                              record.description!.isNotEmpty)
                            _buildDetailRow('描述', record.description!),
                          _buildDetailRow('餐次', record.mealTypeName),
                          _buildDetailRow(
                              '记录时间', record.recordTime ?? record.createdAt),
                          _buildDetailRow('分析状态', record.analysisStatusName),
                          if (record.cost != null && record.cost! > 0) ...[
                            _buildDetailRow(
                                '消费金额', '¥${record.cost!.toStringAsFixed(2)}'),
                            if (record.sourceTag != null)
                              _buildDetailRow(
                                  '消费来源', _sourceLabelName(record.sourceTag!)),
                          ],
                          // V6 A6：详情改归属入口（点"修改"=第 1 步，选成员=第 2 步）
                          _buildAttributionEditRow(
                            record,
                            attrMemberName,
                            () => _showAttributionPicker(
                              record,
                              currentName: attrMemberName,
                              onDone: (newName, newId) {
                                setModalState(() {
                                  attrMemberName = newName;
                                });
                              },
                            ),
                          ),
                        ]),

                        const SizedBox(height: 20),

                        // 营养信息
                        _buildNutritionSection(record),

                        const SizedBox(height: 20),
                      ],
                    ),
                  ),
                ),

                // 底部操作按钮
                Container(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () {
                            Navigator.pop(context);
                            _handleFoodAction(record, 'edit');
                          },
                          icon: const Icon(LucideIcons.edit, size: 18),
                          label: const Text('编辑'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            if (isSaved && savedMealId != null) {
                              final result = await savedMealService
                                  .deleteSavedMeal(savedMealId!);
                              if (result.success) {
                                setModalState(() {
                                  isSaved = false;
                                  savedMealId = null;
                                });
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('已取消收藏')),
                                  );
                                }
                              }
                            } else {
                              final result = await savedMealService
                                  .createSavedMealFromRecord(
                                foodRecordId: record.id,
                                mealName: record.foodName ?? '未命名食物',
                                description: record.description,
                              );
                              if (result.success && result.data != null) {
                                setModalState(() {
                                  isSaved = true;
                                  savedMealId = result.data!.id;
                                });
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('已保存到收藏')),
                                  );
                                }
                              } else if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                      content: Text('收藏失败: ${result.message}')),
                                );
                              }
                            }
                          },
                          icon: Icon(
                            isSaved
                                ? LucideIcons.bookmark
                                : LucideIcons.bookmark,
                            size: 18,
                            color: isSaved ? const Color(0xFFF59E0B) : null,
                          ),
                          label: Text(isSaved ? '已收藏' : '保存为菜品'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor:
                                isSaved ? const Color(0xFFF59E0B) : null,
                            side: BorderSide(
                              color: isSaved
                                  ? const Color(0xFFF59E0B)
                                  : Colors.grey.shade300,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildDetailSection(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AppTextStyles.h6.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.backgroundSecondary,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            children: children,
          ),
        ),
      ],
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: AppTextStyles.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: AppTextStyles.bodyMedium.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNutritionSection(FoodRecord record) {
    // 优先使用 nutritionData 数据，然后是 analysisResult，最后是 nutritionDetail
    final nutritionData = record.nutritionData;
    final analysisResult = record.analysisResult;
    final nutritionDetail = record.nutritionDetail;

    if (nutritionData == null &&
        analysisResult == null &&
        nutritionDetail == null) {
      return _buildDetailSection('营养信息', [
        _buildDetailRow('状态', '暂无营养分析数据'),
      ]);
    }

    final List<Widget> nutritionRows = [];

    if (nutritionData != null) {
      // 使用 nutritionData 数据
      final data = nutritionData;

      // 宏量营养素
      if (data['calories'] != null) {
        nutritionRows.add(
            _buildDetailRow('热量', '${(data['calories'] as num).round()} kcal'));
      }
      if (data['protein'] != null) {
        nutritionRows.add(
            _buildDetailRow('蛋白质', '${(data['protein'] as num).round()} g'));
      }
      if (data['fat'] != null) {
        nutritionRows
            .add(_buildDetailRow('脂肪', '${(data['fat'] as num).round()} g'));
      }
      if (data['carbohydrates'] != null) {
        nutritionRows.add(_buildDetailRow(
            '碳水化合物', '${(data['carbohydrates'] as num).round()} g'));
      }
      if (data['dietary_fiber'] != null) {
        nutritionRows.add(_buildDetailRow(
            '膳食纤维', '${(data['dietary_fiber'] as num).round()} g'));
      }
      if (data['sugar'] != null) {
        nutritionRows
            .add(_buildDetailRow('糖类', '${(data['sugar'] as num).round()} g'));
      }

      // 微量营养素
      if (data['sodium'] != null) {
        nutritionRows
            .add(_buildDetailRow('钠', '${(data['sodium'] as num).round()} mg'));
      }
      if (data['cholesterol'] != null) {
        nutritionRows.add(_buildDetailRow(
            '胆固醇', '${(data['cholesterol'] as num).round()} mg'));
      }

      // 维生素
      if (data['vitamin_a'] != null) {
        nutritionRows.add(_buildDetailRow(
            '维生素A', '${(data['vitamin_a'] as num).round()} μg'));
      }
      if (data['vitamin_c'] != null) {
        nutritionRows.add(_buildDetailRow(
            '维生素C', '${(data['vitamin_c'] as num).round()} mg'));
      }
      if (data['vitamin_d'] != null) {
        nutritionRows.add(_buildDetailRow(
            '维生素D', '${(data['vitamin_d'] as num).round()} μg'));
      }

      // 矿物质
      if (data['calcium'] != null) {
        nutritionRows.add(
            _buildDetailRow('钙', '${(data['calcium'] as num).round()} mg'));
      }
      if (data['iron'] != null) {
        nutritionRows
            .add(_buildDetailRow('铁', '${(data['iron'] as num).round()} mg'));
      }
      if (data['potassium'] != null) {
        nutritionRows.add(
            _buildDetailRow('钾', '${(data['potassium'] as num).round()} mg'));
      }

      // 置信度
      if (data['confidence_score'] != null) {
        final confidence = (data['confidence_score'] as num) * 100;
        nutritionRows.add(_buildDetailRow('置信度', '${confidence.round()}%'));
      }
    } else if (analysisResult != null &&
        analysisResult.nutritionFacts != null) {
      final nutrition = analysisResult.nutritionFacts!;
      final macros = nutrition.macronutrients;
      final vitamins = nutrition.vitaminsMinerals;

      // 基本营养信息
      nutritionRows.addAll([
        _buildDetailRow('热量', '${nutrition.totalCalories.round()} kcal'),
        _buildDetailRow('蛋白质', '${macros.protein.round()} g'),
        _buildDetailRow('脂肪', '${macros.fat.round()} g'),
        _buildDetailRow('碳水化合物', '${macros.carbohydrates.round()} g'),
        _buildDetailRow('膳食纤维', '${macros.dietaryFiber.round()} g'),
        _buildDetailRow('糖类', '${macros.sugar.round()} g'),
      ]);

      // 维生素和矿物质信息（如果有）
      if (vitamins != null) {
        if (vitamins.sodium != null) {
          nutritionRows
              .add(_buildDetailRow('钠', '${vitamins.sodium!.round()} mg'));
        }
        if (vitamins.cholesterol != null) {
          nutritionRows.add(
              _buildDetailRow('胆固醇', '${vitamins.cholesterol!.round()} mg'));
        }
        if (vitamins.vitaminA != null) {
          nutritionRows
              .add(_buildDetailRow('维生素A', '${vitamins.vitaminA!.round()} μg'));
        }
        if (vitamins.vitaminC != null) {
          nutritionRows
              .add(_buildDetailRow('维生素C', '${vitamins.vitaminC!.round()} mg'));
        }
        if (vitamins.calcium != null) {
          nutritionRows
              .add(_buildDetailRow('钙', '${vitamins.calcium!.round()} mg'));
        }
        if (vitamins.iron != null) {
          nutritionRows
              .add(_buildDetailRow('铁', '${vitamins.iron!.round()} mg'));
        }
      }

      // 健康等级
      if (nutrition.healthLevel != null) {
        nutritionRows
            .add(_buildDetailRow('健康等级', '${nutrition.healthLevel}/10'));
      }
    } else if (nutritionDetail != null) {
      // 使用 nutritionDetail 数据
      nutritionRows.addAll([
        _buildDetailRow('热量', '${nutritionDetail.calories.round()} kcal'),
        _buildDetailRow('蛋白质', '${nutritionDetail.protein.round()} g'),
        _buildDetailRow('脂肪', '${nutritionDetail.fat.round()} g'),
        _buildDetailRow('碳水化合物', '${nutritionDetail.carbohydrates.round()} g'),
        _buildDetailRow('膳食纤维', '${nutritionDetail.dietaryFiber.round()} g'),
        _buildDetailRow('糖类', '${nutritionDetail.sugar.round()} g'),
        _buildDetailRow('钠', '${nutritionDetail.sodium.round()} mg'),
        _buildDetailRow('胆固醇', '${nutritionDetail.cholesterol.round()} mg'),
        _buildDetailRow('维生素A', '${nutritionDetail.vitaminA.round()} μg'),
        _buildDetailRow('维生素C', '${nutritionDetail.vitaminC.round()} mg'),
        _buildDetailRow('维生素D', '${nutritionDetail.vitaminD.round()} μg'),
        _buildDetailRow('钙', '${nutritionDetail.calcium.round()} mg'),
        _buildDetailRow('铁', '${nutritionDetail.iron.round()} mg'),
        _buildDetailRow('钾', '${nutritionDetail.potassium.round()} mg'),
      ]);

      // 分析方法和置信度
      if (nutritionDetail.analysisMethod != null) {
        nutritionRows
            .add(_buildDetailRow('分析方法', nutritionDetail.analysisMethod!));
      }
      if (nutritionDetail.confidenceScore != null) {
        nutritionRows.add(_buildDetailRow(
            '置信度', '${(nutritionDetail.confidenceScore! * 100).round()}%'));
      }
    }

    return _buildDetailSection('营养信息', nutritionRows);
  }

  /// 处理食物操作
  void _handleFoodAction(FoodRecord record, String action) {
    switch (action) {
      case 'view':
        _showFoodDetailModal(record);
        break;
      case 'edit':
        _showEditFoodDialog(record);
        break;
      case 'save_as_meal':
        _showSaveAsMealDialog(record);
        break;
      case 'delete':
        _showDeleteConfirmDialog(record);
        break;
    }
  }

  /// 显示删除确认对话框
  void _showDeleteConfirmDialog(FoodRecord record) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除食物记录'),
        content: Text('确定要删除"${record.foodName ?? '未命名食物'}"吗？此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _deleteFoodRecord(record);
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  /// 显示保存为菜品对话框
  void _showSaveAsMealDialog(FoodRecord record) {
    final TextEditingController nameController = TextEditingController(
      text: record.foodName ?? '',
    );
    final TextEditingController descController = TextEditingController(
      text: record.description ?? '',
    );

    String? selectedCategory;
    List<String> selectedTags = [];

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('保存为菜品'),
          content: SizedBox(
            width: MediaQuery.of(context).size.width * 0.8,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 菜品名称
                  TextField(
                    controller: nameController,
                    decoration: const InputDecoration(
                      labelText: '菜品名称 *',
                      border: OutlineInputBorder(),
                    ),
                    maxLength: 100,
                  ),
                  const SizedBox(height: 16),

                  // 描述
                  TextField(
                    controller: descController,
                    decoration: const InputDecoration(
                      labelText: '描述',
                      border: OutlineInputBorder(),
                    ),
                    maxLines: 3,
                    maxLength: 500,
                  ),
                  const SizedBox(height: 16),

                  // 分类选择
                  const Text('分类',
                      style: TextStyle(fontWeight: FontWeight.w500)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _availableCategories.map((category) {
                      final isSelected = selectedCategory == category;
                      return GestureDetector(
                        onTap: () {
                          setState(() {
                            selectedCategory = isSelected ? null : category;
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppColors.primary
                                : Colors.grey[100],
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isSelected
                                  ? AppColors.primary
                                  : Colors.grey[300]!,
                            ),
                          ),
                          child: Text(
                            category,
                            style: TextStyle(
                              color: isSelected ? Colors.white : Colors.black87,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),

                  // 标签选择
                  const Text('标签',
                      style: TextStyle(fontWeight: FontWeight.w500)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _availableTags.map((tag) {
                      final isSelected = selectedTags.contains(tag);
                      return GestureDetector(
                        onTap: () {
                          setState(() {
                            if (isSelected) {
                              selectedTags.remove(tag);
                            } else {
                              selectedTags.add(tag);
                            }
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppColors.primary.withValues(alpha: 0.1)
                                : Colors.grey[100],
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isSelected
                                  ? AppColors.primary
                                  : Colors.grey[300]!,
                            ),
                          ),
                          child: Text(
                            tag,
                            style: TextStyle(
                              color: isSelected
                                  ? AppColors.primary
                                  : Colors.black87,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),

                  // 营养信息预览
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.grey[50],
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.grey[200]!),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '营养信息预览',
                          style: TextStyle(fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 8),
                        _buildNutritionPreview(record),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () {
                final mealName = nameController.text.trim();
                if (mealName.isNotEmpty) {
                  Navigator.pop(context);
                  _saveAsMeal(
                    record,
                    mealName,
                    descController.text.trim(),
                    selectedCategory,
                    selectedTags,
                  );
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('请输入菜品名称')),
                  );
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
              ),
              child: const Text(
                '保存',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
    // 注意：不要手动dispose controller，对话框关闭后会自动处理
  }

  Widget _buildNutritionPreview(FoodRecord record) {
    final analysisResult = record.analysisResult;
    final nutritionDetail = record.nutritionDetail;

    if (analysisResult == null && nutritionDetail == null) {
      return const Text('暂无营养信息', style: TextStyle(color: Colors.grey));
    }

    double calories = 0;
    double protein = 0;
    double fat = 0;
    double carbs = 0;

    // 优先使用 nutritionDetail（数据库真实营养数据），其次 analysisResult.nutritionFacts
    if (nutritionDetail != null) {
      calories = nutritionDetail.calories;
      protein = nutritionDetail.protein;
      fat = nutritionDetail.fat;
      carbs = nutritionDetail.carbohydrates;
    } else if (analysisResult != null &&
        analysisResult.nutritionFacts != null) {
      calories = analysisResult.nutritionFacts!.totalCalories;
      protein = analysisResult.nutritionFacts!.macronutrients.protein;
      fat = analysisResult.nutritionFacts!.macronutrients.fat;
      carbs = analysisResult.nutritionFacts!.macronutrients.carbohydrates;
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      children: [
        _buildNutrientChip('热量', '${calories.round()} kcal', Colors.orange),
        _buildNutrientChip('蛋白质', '${protein.round()} g', Colors.blue),
        _buildNutrientChip('脂肪', '${fat.round()} g', Colors.green),
        _buildNutrientChip('碳水', '${carbs.round()} g', Colors.purple),
      ],
    );
  }

  Widget _buildNutrientChip(String label, String value, Color color) {
    return Column(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: Colors.grey[600],
          ),
        ),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            value,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _saveAsMeal(
    FoodRecord record,
    String mealName,
    String description,
    String? category,
    List<String> tags,
  ) async {
    try {
      final savedMealService = SavedMealService();
      final result = await savedMealService.createSavedMealFromRecord(
        foodRecordId: record.id,
        mealName: mealName,
        description: description.isNotEmpty ? description : null,
        category: category,
        tags: tags.isNotEmpty ? tags : null,
      );

      if (mounted) {
        if (result.success) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('菜品"$mealName"保存成功！'),
              backgroundColor: AppColors.success,
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('保存失败: ${result.message}'),
              backgroundColor: AppColors.error,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('保存菜品失败: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  void _showEditFoodDialog(FoodRecord record) {
    final nameController = TextEditingController(text: record.foodName ?? '');
    final descController =
        TextEditingController(text: record.description ?? '');
    final costController = TextEditingController(
      text: record.cost != null ? record.cost.toString() : '',
    );
    int selectedMealType = record.mealType;
    // 确保来源标签在允许的范围内
    const allowedSourceTags = [
      'canteen',
      'delivery',
      'home',
      'restaurant',
      'snack',
      'other'
    ];
    String? selectedSourceTag = (record.sourceTag != null &&
            allowedSourceTags.contains(record.sourceTag))
        ? record.sourceTag
        : null;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('编辑食物记录'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: '食物名称',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: selectedMealType,
                  decoration: const InputDecoration(
                    labelText: '用餐类型',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('早餐')),
                    DropdownMenuItem(value: 2, child: Text('午餐')),
                    DropdownMenuItem(value: 4, child: Text('加餐')),
                    DropdownMenuItem(value: 3, child: Text('晚餐')),
                    DropdownMenuItem(value: 5, child: Text('夜宵')),
                  ],
                  onChanged: (value) {
                    setDialogState(() => selectedMealType = value ?? 1);
                  },
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: descController,
                  decoration: const InputDecoration(
                    labelText: '描述',
                    border: OutlineInputBorder(),
                  ),
                  maxLines: 2,
                ),
                const SizedBox(height: 16),
                // M2: 消费金额
                TextField(
                  controller: costController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: '消费金额（选填）',
                    suffixText: '元',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                // M2: 消费来源
                DropdownButtonFormField<String?>(
                  initialValue: selectedSourceTag,
                  decoration: const InputDecoration(
                    labelText: '消费来源（选填）',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: null, child: Text('不选择')),
                    DropdownMenuItem(value: 'canteen', child: Text('食堂')),
                    DropdownMenuItem(value: 'delivery', child: Text('外卖')),
                    DropdownMenuItem(value: 'home', child: Text('自制')),
                    DropdownMenuItem(value: 'restaurant', child: Text('餐厅')),
                    DropdownMenuItem(value: 'snack', child: Text('加餐')),
                    DropdownMenuItem(value: 'other', child: Text('其他')),
                  ],
                  onChanged: (value) {
                    setDialogState(() => selectedSourceTag = value);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () async {
                final costValue = costController.text.trim().isEmpty
                    ? null
                    : double.tryParse(costController.text.trim());
                final foodData = FoodRecordCreate(
                  recordDate: record.recordDate,
                  recordTime: record.recordTime,
                  mealType: selectedMealType,
                  foodName: nameController.text.trim(),
                  description: descController.text.trim().isEmpty
                      ? null
                      : descController.text.trim(),
                  imageUrl: record.imageUrl,
                  recordingMethod: record.recordingMethod,
                  cost: costValue,
                  sourceTag: selectedSourceTag,
                );

                final result =
                    await _foodService.updateFoodRecord(record.id, foodData);
                if (context.mounted) {
                  Navigator.pop(context);
                  if (result.success) {
                    // 清除缓存确保重新加载时获取最新数据
                    await _foodService
                        .invalidateRecordsCache(record.recordDate);
                    _loadRecords();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('食物记录已更新')),
                      );
                    }
                  } else {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('更新失败: ${result.message}')),
                      );
                    }
                  }
                }
              },
              child: const Text('保存'),
            ),
          ],
        ), // AlertDialog & builder
      ), // StatefulBuilder
    ); // showDialog
  }

  /// 删除食物记录
  void _deleteFoodRecord(FoodRecord record) async {
    try {
      final result = await _foodService.deleteFoodRecord(record.id);
      if (result.success || result.notFound) {
        final dateString =
            '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}';
        await _foodService.invalidateRecordsCache(dateString);
        setState(() {
          _records.removeWhere((r) => r.id == record.id);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(result.notFound ? '记录已不存在，已从列表移除' : '食物记录已删除')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('删除失败: ${result.message}')),
        );
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除失败: $e')),
      );
    }
  }

  String _sourceLabelName(String key) {
    const labels = {
      'canteen': '食堂',
      'delivery': '外卖',
      'home': '家里',
      'restaurant': '餐厅',
      'snack': '加餐',
      'other': '其他',
    };
    return labels[key] ?? key;
  }
}
