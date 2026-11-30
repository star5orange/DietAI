import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:intl/intl.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../services/food_service.dart';
import '../../../../services/saved_meal_service.dart';
import '../../../../services/goal_tracking_service.dart';
import '../../../../services/wellness_service.dart';
import '../../../../core/services/api_service.dart';
import '../../../../core/services/tts_service.dart';
import '../../../../core/utils/route_observer.dart';
import '../../../../shared/domain/models/food_model.dart';
import '../../../../shared/domain/models/saved_meal_model.dart';
import '../../../../shared/presentation/widgets/error_handler.dart';
import '../../../../shared/presentation/widgets/water_intake_widget.dart';
import '../../../../shared/presentation/widgets/solar_term_today_widget.dart';
import '../../../../core/themes/app_colors.dart';
import '../../../../core/themes/app_text_styles.dart';
import '../widgets/food_record_modal.dart';
import '../../../camera/presentation/pages/camera_page.dart';
import '../../../pet/presentation/providers/pet_provider.dart';
import '../../../pet/presentation/widgets/pet_health_score_card.dart';
import '../../../pet/presentation/widgets/pet_avatar_display.dart';
import '../../../pet/presentation/widgets/add_feeding_record_modal.dart';
import '../../../pet/data/real_pet_api_service.dart';
import '../../../profile/presentation/providers/profile_provider.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../../shared/domain/models/user_model.dart';
import '../../../cost/data/services/cost_service.dart';
import 'meal_selection_page.dart';
import 'text_describe_page.dart';
import 'voice_record_page.dart';
import '../../../saved_meals/presentation/pages/saved_meals_page.dart';
import '../../../exam/presentation/pages/exam_upload_page.dart';
import '../../../profile/presentation/pages/home_layout_page.dart';
import '../../../profile/presentation/widgets/profile_edit_sheet.dart';
import 'home_preference_page.dart';
import '../../domain/home_layout.dart';
import '../providers/home_layout_provider.dart';
import '../../../family/providers/family_members_provider.dart';
import '../../../family/presentation/widgets/member_scope_switcher.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> with RouteAware {
  final TtsService _ttsService = TtsService(); // 语音引导（老年人友好）
  final FoodService _foodService = FoodService();
  List<FoodRecord> _todayRecords = [];
  DailyNutritionSummary? _dailySummary;
  bool _isLoading = true;
  bool _macroNutrientsExpanded = false;
  DateTime _selectedDate = DateTime.now();
  double _targetCalories = 2000.0;
  double _targetProtein = 150.0;
  double _targetCarbs = 250.0;
  double? _pendingCostAmount;
  String? _pendingCostSource;
  double _targetFat = 65.0;
  final GoalTrackingService _goalTrackingService = GoalTrackingService();
  int _streakDays = 0;
  final WellnessService _wellnessService = WellnessService();
  String? _solarTermChanged; // 节气切换时显示新节气名，null表示无切换
  String? _solarTermWellness; // 新节气养生要点
  Map<String, dynamic>? _upcomingSolarTerm; // 即将到来的节气（3天内）

  // ===== 宠物健康切换 =====
  int? _selectedPetIndex; // null = 我的健康, 0/1... = 宠物
  final RealPetApiService _petApi = RealPetApiService();
  List<Map<String, dynamic>> _pets = [];
  bool _isLoadingPets = true;
  // 宠物饮食记录（从 API 获取）
  List<Map<String, dynamic>> _petFeedingRecords = [];
  bool _isLoadingPetData = false;
  Map<String, dynamic>? _petDailySummary;
  List<Map<String, dynamic>> _petVaccineRecords = [];
  Map<String, dynamic>? _petFeedingPlan;
  // 当前宠物最新体重
  double? _petLatestWeight;
  // ============================
  final SavedMealService _savedMealService = SavedMealService();
  final CostService _costService = CostService(ApiService());
  List<SavedMeal> _favoriteMeals = [];
  CostStats? _weekCostStats;

  /// 从 pet 数据中解析 avatar_emotions
  Map<String, String>? _parseEmotionUrls(Map<String, dynamic> pet) {
    final emotions = pet['avatar_emotions'] as Map<String, dynamic>?;
    if (emotions == null || emotions.isEmpty) return null;
    return emotions.map((k, v) => MapEntry(k, v?.toString() ?? ''));
  }

  @override
  void initState() {
    super.initState();
    _loadTodayData();
    _loadPets();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void didPopNext() {
    // 从其他页面返回首页时自动刷新（创建断食计划/更新体重/修改目标等操作后目标自动更新）
    if (mounted) {
      _loadDataForDate(_selectedDate);
      _checkSolarTermChange();
    }
  }

  Future<void> _loadTodayData() async {
    await _loadDataForDate(DateTime.now());
    _checkSolarTermChange();
  }

  /// 检测节气是否切换，如果切换则显示通知横幅
  Future<void> _checkSolarTermChange() async {
    try {
      final result = await _wellnessService.getCurrentSolarTerm();
      if (!result.success || result.data == null) return;

      final currentTerm = result.data!['name'] as String? ?? '';
      final wellness = result.data!['wellness'] as String? ?? '';
      final upcoming = result.data!['upcoming'] as Map<String, dynamic>?;
      final prefs = await SharedPreferences.getInstance();
      // 节气缓存按登录账号隔离，避免切换账号后误报节气切换/预告
      final userId = ref.read(currentUserProvider)?.id ?? 0;
      final lastTerm = prefs.getString('last_solar_term_$userId') ?? '';

      if (lastTerm.isNotEmpty && currentTerm != lastTerm) {
        // 节气已切换
        if (mounted) {
          setState(() {
            _solarTermChanged = currentTerm;
            _solarTermWellness = wellness;
          });
        }
      }

      // 检查即将到来的节气（3天内）
      if (upcoming != null && mounted) {
        final upcomingName = upcoming['name'] as String? ?? '';
        final daysAhead = upcoming['days_ahead'] as int? ?? 0;
        final lastUpcoming =
            prefs.getString('last_upcoming_solar_term_$userId') ?? '';
        // 仅当节气预告未展示过时显示
        if (upcomingName.isNotEmpty &&
            '$upcomingName$daysAhead' != lastUpcoming) {
          setState(() => _upcomingSolarTerm = upcoming);
        }
      }

      // 更新缓存的节气
      await prefs.setString('last_solar_term_$userId', currentTerm);
    } catch (_) {
      // 非关键功能，静默失败
    }
  }

  Future<void> _loadDataForDate(DateTime date) async {
    setState(() => _isLoading = true);

    // 重置目标值，避免使用旧账号的数据
    _targetCalories = 2000.0;
    _targetProtein = 150.0;
    _targetCarbs = 250.0;
    _targetFat = 65.0;

    try {
      final dateStr = DateFormat('yyyy-MM-dd').format(date);
      // V6 T13：按归属范围过滤（self→0 本人；member→id；family→null 不过滤）
      final memberFilter =
          ref.read(familyMembersProvider).scope.queryMemberId;
      final result = await _foodService.getFoodRecords(
        startDate: dateStr,
        endDate: dateStr,
        intMemberIdFilter: memberFilter,
      );
      print(
          '📋 Records API: success=${result.success}, records=${result.data?.records.length ?? 0}, message=${result.message}');
      DailyNutritionSummary? summary;
      try {
        final summaryResult =
            await _foodService.getDailyNutritionSummary(dateStr,
                intMemberIdFilter: memberFilter);
        summary = summaryResult.data;
      } catch (_) {}

      // 加载连续打卡天数
      try {
        final userService = ref.read(userServiceProvider);
        final statsResult = await userService.getUserStats();
        if (statsResult.isSuccess && statsResult.data != null) {
          _streakDays = statsResult.data!.streakDays;
        }
      } catch (_) {}

      // 加载本周消费统计（仅在今日加载）
      if (DateFormat('yyyy-MM-dd').format(date) ==
          DateFormat('yyyy-MM-dd').format(DateTime.now())) {
        try {
          _weekCostStats = await _costService.getCostStats(period: 'week');
        } catch (_) {}
      }


      // 加载收藏餐食（取前6个常用，去重）
      try {
        final mealsResult = await _savedMealService.getSavedMeals(pageSize: 20);
        if (mealsResult.success && mealsResult.data != null) {
          // 根据菜品名称去重
          final uniqueMeals = <String, SavedMeal>{};
          for (final meal in mealsResult.data!) {
            uniqueMeals[meal.mealName] = meal;
          }
          _favoriteMeals = uniqueMeals.values.take(6).toList();
        }
      } catch (_) {}

      // 加载个性化每日营养目标
      try {
        // 先确保用户资料已加载
        final userProfile = await ref
            .read(userProfileProvider.notifier)
            .loadUserProfileAndGet();

        // 卡路里目标优先使用用户设置的值（不依赖 getDailyStatus API）
        // 注意：targetCalories 默认是 0.0 而非 null，需要同时判断 > 0
        if (userProfile?.targetCalories != null &&
            userProfile!.targetCalories! > 0) {
          _targetCalories = userProfile.targetCalories!.toDouble();
          print('✅ 使用用户设置的卡路里目标: $_targetCalories');
        }

        final goalResult = await _goalTrackingService.getDailyStatus();
        if (goalResult.success && goalResult.data != null) {
          final targets =
              goalResult.data!['daily_targets'] as Map<String, dynamic>?;
          if (targets != null) {
            _targetProtein =
                (targets['protein'] as num?)?.toDouble() ?? _targetProtein;
            _targetCarbs =
                (targets['carbs'] as num?)?.toDouble() ?? _targetCarbs;
            _targetFat = (targets['fat'] as num?)?.toDouble() ?? _targetFat;

            // 如果用户未设置有效的卡路里目标，使用系统计算值
            if (userProfile?.targetCalories == null ||
                userProfile!.targetCalories! <= 0) {
              _targetCalories =
                  (targets['calories'] as num?)?.toDouble() ?? _targetCalories;
              print('📊 使用系统计算的卡路里目标: $_targetCalories');
            }
          }
        }
      } catch (_) {}

      if (mounted) {
        final records = result.data?.records ?? [];

        // M2: 如果汇总有热量但记录列表为空，重试一次 records API
        if (records.isEmpty && summary != null && summary.totalCalories > 0) {
          print('⚠️ 汇总有热量(${summary.totalCalories})但记录为空，重试records API...');
          await Future.delayed(const Duration(milliseconds: 500));
          try {
            final retryResult = await _foodService.getFoodRecords(
              startDate: dateStr,
              endDate: dateStr,
              intMemberIdFilter: memberFilter,
            );
            final retryRecords = retryResult.data?.records ?? [];
            if (retryRecords.isNotEmpty) {
              print('✅ 重试成功，获取到 ${retryRecords.length} 条记录');
              setState(() {
                _todayRecords = retryRecords;
                _dailySummary = summary;
                _isLoading = false;
              });
              _updatePetState();
              return;
            }
          } catch (e) {
            print('⚠️ 重试失败: $e');
          }
        }

        setState(() {
          _todayRecords = records;
          _dailySummary = summary;
          _isLoading = false;
        });
        _updatePetState();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ErrorHandler.showError(context, e.toString());
      }
    }
  }

  void _updatePetState() {
    final currentCalories = _dailySummary?.totalCalories ?? 0.0;
    final noRecordToday = _todayRecords.isEmpty;
    final effectiveTarget =
        ref.read(userProfileProvider).value?.targetCalories?.toDouble() ??
            _targetCalories;
    ref.read(petProvider.notifier).updateState(
          consumed: currentCalories,
          target: effectiveTarget,
          noRecordToday: noRecordToday,
        );
  }

  /// 宠物健康切换器 —— "我的健康" 与宠物名称的 Chip 切换
  Widget _buildPetSwitcher() {
    return Container(
      color: AppColors.backgroundCard,
      padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                _buildPetChip('我的健康', null, _selectedPetIndex == null),
                const SizedBox(width: 8),
                if (_isLoadingPets)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else
                  ..._pets.asMap().entries.map(
                        (e) => Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _buildPetChip(
                            e.value['name'] as String? ?? '宠物',
                            e.key,
                            _selectedPetIndex == e.key,
                          ),
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPetChip(String label, int? index, bool isSelected) {
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedPetIndex = index;
          // 切换时初始化宠物饮食记录
          if (index != null) {
            _initPetFeedingRecords(index);
          }
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primary : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? AppColors.primary : AppColors.borderLight,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              index == null ? LucideIcons.user : Icons.pets,
              size: 14,
              color: isSelected ? Colors.white : AppColors.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? Colors.white : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _initPetFeedingRecords(int petIndex) {
    // 选中宠物时从 API 加载数据
    if (petIndex < _pets.length) {
      final petId = (_pets[petIndex]['id'] as num?)?.toInt() ?? 0;
      _loadPetData(petId);
    }
  }

  /// 从后端 API 加载当前用户的宠物列表
  Future<void> _loadPets() async {
    try {
      final result = await _petApi.getPets();
      if (mounted && result.isSuccess && result.data != null) {
        final pets =
            List<Map<String, dynamic>>.from(result.data!['pets'] ?? []);
        setState(() {
          _pets = pets;
          _isLoadingPets = false;
        });
      } else {
        if (mounted) setState(() => _isLoadingPets = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingPets = false);
    }
  }

  /// 从后端 API 加载指定宠物的今日饮食、汇总、疫苗和喂食计划
  Future<void> _loadPetData(int petId) async {
    setState(() => _isLoadingPetData = true);
    try {
      final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());

      // 并行请求
      final results = await Future.wait([
        _petApi.getFeedingRecords(petId, limit: 50),
        _petApi.getDailySummary(petId, todayStr),
        _petApi.getVaccineRecords(petId),
        _petApi.getFeedingPlan(petId),
        _petApi.getWeightRecords(petId),
      ]);

      final feedingResult = results[0];
      final summaryResult = results[1];
      final vaccineResult = results[2];
      final planResult = results[3];
      final weightResult = results[4];

      if (!mounted) return;

      // 饮食记录（仅保留今日记录）
      List<Map<String, dynamic>> records = [];
      if (feedingResult.isSuccess && feedingResult.data != null) {
        final raw = feedingResult.data!['records'] as List?;
        if (raw != null) {
          records = raw.where((r) {
            // 过滤：只保留今日记录
            final rt = (r as Map<String, dynamic>)['record_time'] as String?;
            if (rt == null) return false;
            return rt.startsWith(todayStr);
          }).map((r) {
            final m = Map<String, dynamic>.from(r as Map);
            // 映射字段名以兼容现有 UI
            m['food'] = m['food_name'] ?? '';
            m['amount_g'] = (m['amount_grams'] as num?)?.toDouble() ?? 0;
            m['calories'] = (m['calories'] as num?)?.toDouble() ?? 0;
            m['protein'] = (m['protein'] as num?)?.toDouble() ?? 0;
            m['fat'] = 0.0; // feeding record may not have fat
            m['type'] = '干粮'; // default
            final rt = m['record_time'] as String?;
            m['time'] = rt != null
                ? rt.substring(
                    rt.length >= 16 ? 11 : 0, rt.length >= 16 ? 16 : rt.length)
                : '';
            return m;
          }).toList();
        }
      }

      // 每日汇总
      Map<String, dynamic>? dailySummary;
      if (summaryResult.isSuccess && summaryResult.data != null) {
        dailySummary = summaryResult.data;
      }

      // 疫苗记录
      List<Map<String, dynamic>> vaccineRecords = [];
      if (vaccineResult.isSuccess && vaccineResult.data != null) {
        final raw = vaccineResult.data!['records'] as List?;
        if (raw != null) {
          vaccineRecords = raw.map((r) {
            final m = Map<String, dynamic>.from(r as Map);
            // 计算疫苗状态
            final nextDate = m['next_vaccination_date'] as String?;
            final today = DateTime.now();
            if (nextDate != null) {
              final next = DateTime.tryParse(nextDate);
              if (next != null) {
                m['status'] = next.isBefore(today) ? '已过期' : '正常';
              } else {
                m['status'] = '正常';
              }
            } else {
              m['status'] = '正常';
            }
            m['name'] = m['vaccine_name'] ?? '';
            m['date'] = m['vaccinated_at'] ?? '';
            m['next_date'] = nextDate ?? '';
            return m;
          }).toList();
        }
      }

      // 喂食计划（含目标热量等）
      Map<String, dynamic>? feedingPlan;
      if (planResult.isSuccess && planResult.data != null) {
        feedingPlan = planResult.data;
      }

      // 最新体重
      double? latestWeight;
      if (weightResult.isSuccess && weightResult.data != null) {
        final weightList = weightResult.data!['records'] as List?;
        if (weightList != null && weightList.isNotEmpty) {
          final latest = Map<String, dynamic>.from(weightList.first as Map);
          latestWeight = (latest['weight'] as num?)?.toDouble();
        }
      }

      setState(() {
        _petFeedingRecords = records;
        _petDailySummary = dailySummary;
        _petVaccineRecords = vaccineRecords;
        _petFeedingPlan = feedingPlan;
        _petLatestWeight = latestWeight;
        _isLoadingPetData = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingPetData = false);
    }
  }

  /// 宠物健康视图 — 替换首页内容（从后端 API 获取数据）
  Widget _buildPetHealthView() {
    final pet = _pets[_selectedPetIndex!];
    final petName = pet['name'] as String? ?? '宠物';
    final petId = (pet['id'] as num?)?.toInt() ?? 0;
    final species = pet['species'] as String? ?? '';
    final breed = pet['breed'] as String? ?? '';
    final birthDate = pet['birth_date'] as String?;

    // 计算年龄
    String ageText = '未知';
    if (birthDate != null) {
      try {
        final birth = DateTime.parse(birthDate);
        final now = DateTime.now();
        final years = now.year - birth.year;
        if (years > 0) {
          ageText = '$years岁';
        } else {
          final months =
              now.month - birth.month + (now.day >= birth.day ? 0 : -1);
          ageText = '${months > 0 ? months : 1}个月';
        }
      } catch (_) {
        ageText = '未知';
      }
    }

    // 体重
    final weight = _petLatestWeight ?? '未知';
    final weightText =
        weight is double ? '${weight.toStringAsFixed(1)}kg' : '$weight';

    // 目标热量：优先使用喂食计划，其次用每日汇总，最后估算
    double targetCal;
    if (_petFeedingPlan != null &&
        (_petFeedingPlan!['daily_calories'] != null ||
            _petFeedingPlan!['target_calories'] != null)) {
      targetCal = ((_petFeedingPlan!['daily_calories'] ??
              _petFeedingPlan!['target_calories']) as num)
          .toDouble();
    } else if (_petDailySummary != null &&
        _petDailySummary!['target_calories'] != null) {
      targetCal = (_petDailySummary!['target_calories'] as num).toDouble();
    } else {
      targetCal = _estimateCalorieTarget(pet);
    }

    // 从饮食记录汇总
    final totalCalories = _petFeedingRecords.fold<double>(
      0,
      (sum, r) => sum + ((r['calories'] as num?)?.toDouble() ?? 0),
    );
    final totalProtein = _petFeedingRecords.fold<double>(
      0,
      (sum, r) => sum + ((r['protein'] as num?)?.toDouble() ?? 0),
    );
    final totalFat = _petFeedingRecords.fold<double>(
      0,
      (sum, r) => sum + ((r['fat'] as num?)?.toDouble() ?? 0),
    );

    // 如果每日汇总有更准确的数据，优先使用
    final summaryCalories = _petDailySummary?['total_calories'] != null
        ? (_petDailySummary!['total_calories'] as num).toDouble()
        : null;
    final displayCalories = summaryCalories != null && summaryCalories > 0
        ? summaryCalories
        : totalCalories;
    final displayProtein = _petDailySummary?['total_protein'] != null
        ? (_petDailySummary!['total_protein'] as num).toDouble()
        : totalProtein;
    final displayFat = _petDailySummary?['total_fat'] != null
        ? (_petDailySummary!['total_fat'] as num).toDouble()
        : totalFat;

    final progress =
        targetCal > 0 ? (displayCalories / targetCal).clamp(0.0, 1.5) : 0.0;

    // 蛋白质和脂肪目标估算
    final proteinTarget = _estimateProteinTarget(pet);
    final fatTarget = _estimateFatTarget(pet);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 宠物信息头部
        Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.primarySurface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: PetAvatarDisplay(
                  emotion: 'normal',
                  size: 44,
                  breed: breed,
                  species: species,
                  customImageUrl: pet['avatar_url'] as String?,
                  emotionUrls: _parseEmotionUrls(pet),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$petName 的健康',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  Text(
                    '$breed · $ageText · $weightText',
                    style: AppTextStyles.bodySmall
                        .copyWith(color: AppColors.textTertiary),
                  ),
                ],
              ),
            ),
            // 跳转到宠物详情
            GestureDetector(
              onTap: () => context.push('/real-pet-detail/$petId', extra: pet),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.primarySurface,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text(
                  '详情',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // 加载中
        if (_isLoadingPetData)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(40),
              child: CircularProgressIndicator(),
            ),
          )
        else ...[
          // 卡路里圆环
          _buildPetCalorieCard(displayCalories, targetCal, progress, petName),
          const SizedBox(height: 20),

          // 营养素进度
          _buildPetNutrientRow(
              '蛋白质', displayProtein, proteinTarget, AppColors.info),
          const SizedBox(height: 10),
          _buildPetNutrientRow('脂肪', displayFat, fatTarget, AppColors.warning),

          const SizedBox(height: 20),

          // 健康评分卡
          PetHealthScoreCard.autoCompute(
            feedingRecords: _petFeedingRecords,
            targetCalories: targetCal,
            weight: weight is double ? weight : 5.0,
            vaccineRecords: _petVaccineRecords,
          ),

          // 疫苗到期提醒
          _buildVaccineReminder(),

          const SizedBox(height: 24),

          // 今日饮食
          Row(
            children: [
              const Text('今日饮食',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const Spacer(),
              Text(
                '目标 ${targetCal.round()} kcal',
                style: AppTextStyles.bodySmall
                    .copyWith(color: AppColors.textTertiary),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 饮食记录列表
          if (_petFeedingRecords.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Center(
                child: Text('暂未记录饮食',
                    style: TextStyle(color: AppColors.textTertiary)),
              ),
            )
          else
            ..._petFeedingRecords.asMap().entries.map(
                  (entry) => _buildPetFeedingDismissible(
                      entry.key, entry.value, petId),
                ),
        ],

        const SizedBox(height: 40),
      ],
    );
  }

  Widget _buildPetFeedingDismissible(
      int index, Map<String, dynamic> record, int petId) {
    final recordId = record['id'];
    return Dismissible(
      key: ValueKey('home_pet_feed_${recordId ?? index}_${record['time']}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: AppColors.error,
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Icon(LucideIcons.trash2, color: Colors.white),
      ),
      confirmDismiss: (_) async {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('确认删除'),
            content: Text('删除「${record['food']}」的饮食记录？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: TextButton.styleFrom(foregroundColor: AppColors.error),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        return confirmed ?? false;
      },
      onDismissed: (_) async {
        final recordId = record['id'] as int?;
        if (recordId != null) {
          try {
            await _petApi.deleteFeedingRecord(petId, recordId);
          } catch (_) {}
        }
        setState(() {
          _petFeedingRecords.removeAt(index);
        });
      },
      child: _buildPetFeedingItem(record),
    );
  }

  Widget _buildPetCalorieCard(
      double total, double target, double progress, String petName) {
    final color = progress > 1.1
        ? AppColors.error
        : progress < 0.5
            ? AppColors.warning
            : AppColors.primary;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 90,
            height: 90,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 90,
                  height: 90,
                  child: CircularProgressIndicator(
                    value: progress.clamp(0.0, 1.0),
                    strokeWidth: 8,
                    backgroundColor: AppColors.borderLight,
                    valueColor: AlwaysStoppedAnimation<Color>(color),
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${total.round()}',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: color,
                      ),
                    ),
                    Text(
                      'kcal',
                      style: AppTextStyles.bodySmall
                          .copyWith(color: AppColors.textTertiary),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$petName 今日摄入',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  '目标 $target kcal',
                  style: AppTextStyles.bodySmall
                      .copyWith(color: AppColors.textTertiary),
                ),
                const SizedBox(height: 8),
                Text(
                  progress > 1.0
                      ? '已超出 ${(total - target).round()} kcal'
                      : '还差 ${(target - total).round()} kcal',
                  style: TextStyle(
                    fontSize: 13,
                    color: progress > 1.0 ? AppColors.error : AppColors.success,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 疫苗到期提醒卡片
  Widget _buildVaccineReminder() {
    final now = DateTime.now();
    final warnings = <Map<String, dynamic>>[];
    for (final v in _petVaccineRecords) {
      final nextStr = v['next_vaccination_date'] as String?;
      if (nextStr == null || nextStr.isEmpty) continue;
      final next = DateTime.tryParse(nextStr);
      if (next == null) continue;
      final daysLeft = next.difference(now).inDays;
      if (daysLeft <= 30) {
        warnings.add({
          'name': v['vaccine_name'] ?? v['name'] ?? '',
          'next': nextStr,
          'daysLeft': daysLeft,
        });
      }
    }
    if (warnings.isEmpty) return const SizedBox.shrink();

    return Column(
      children: [
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.warning.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border:
                Border.all(color: AppColors.warning.withValues(alpha: 0.25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(LucideIcons.syringe, size: 16, color: AppColors.warning),
                  SizedBox(width: 6),
                  Text('疫苗提醒',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.warning)),
                ],
              ),
              const SizedBox(height: 8),
              ...warnings.map((w) {
                final days = w['daysLeft'] as int;
                final isOverdue = days < 0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: [
                      Text(isOverdue ? '🔴' : '🟡',
                          style: const TextStyle(fontSize: 12)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('${w['name']}',
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w500)),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: isOverdue
                              ? AppColors.error.withValues(alpha: 0.1)
                              : AppColors.warning.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          isOverdue ? '已过期 ${-days}天' : '$days天后',
                          style: TextStyle(
                            fontSize: 11,
                            color:
                                isOverdue ? AppColors.error : AppColors.warning,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPetNutrientRow(
      String label, double value, double target, Color color) {
    final progress = target > 0 ? (value / target).clamp(0.0, 1.0) : 1.0;
    return Row(
      children: [
        SizedBox(
          width: 48,
          child: Text(label, style: AppTextStyles.bodySmall),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 8,
              backgroundColor: AppColors.borderLight,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 64,
          child: Text(
            '${value.toStringAsFixed(0)} / ${target.toStringAsFixed(0)}g',
            style:
                AppTextStyles.bodySmall.copyWith(color: AppColors.textTertiary),
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  }

  Widget _buildPetFeedingItem(Map<String, dynamic> record) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.primarySurface,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Center(
              child: Text(
                record['type'] == '干粮'
                    ? '🟤'
                    : record['type'] == '湿粮'
                        ? '🥫'
                        : record['type'] == '鲜食'
                            ? '🍖'
                            : '🍪',
                style: const TextStyle(fontSize: 16),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (record['food'] as String?) ?? '',
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '${record['type'] ?? '干粮'} · ${record['amount_g'] ?? 0}g',
                  style: AppTextStyles.bodySmall
                      .copyWith(color: AppColors.textTertiary),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${((record['calories'] as num?)?.toDouble() ?? 0).round()} kcal',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary,
                ),
              ),
              Text(
                (record['time'] as String?) ?? '',
                style: AppTextStyles.bodySmall
                    .copyWith(color: AppColors.textTertiary),
              ),
            ],
          ),
        ],
      ),
    );
  }

  double _estimateCalorieTarget(Map<String, dynamic> pet) {
    final weight = _petLatestWeight;
    final species = pet['species'] as String? ?? '';
    if (weight == null) {
      return _defaultValue(species, 250.0, 350.0, 300.0);
    }
    return weight * _speciesFactor(species, 50, 40, 45);
  }

  double _estimateProteinTarget(Map<String, dynamic> pet) {
    final weight = _petLatestWeight;
    final species = pet['species'] as String? ?? '';
    if (weight == null) {
      return _defaultValue(species, 20.0, 25.0, 22.0);
    }
    return weight * _speciesFactor(species, 4.5, 3.2, 3.8);
  }

  double _estimateFatTarget(Map<String, dynamic> pet) {
    final weight = _petLatestWeight;
    final species = pet['species'] as String? ?? '';
    if (weight == null) {
      return _defaultValue(species, 10.0, 14.0, 12.0);
    }
    return weight * _speciesFactor(species, 1.8, 1.4, 1.6);
  }

  double _speciesFactor(
      String species, double catVal, double dogVal, double otherVal) {
    if (species == 'cat') return catVal;
    if (species == 'dog') return dogVal;
    return otherVal;
  }

  double _defaultValue(
      String species, double catVal, double dogVal, double otherVal) {
    if (species == 'cat') return catVal;
    if (species == 'dog') return dogVal;
    return otherVal;
  }

  void _showAddPetFeedingModal() async {
    if (_selectedPetIndex == null || _selectedPetIndex! >= _pets.length) return;
    final pet = _pets[_selectedPetIndex!];
    final petId = (pet['id'] as num?)?.toInt() ?? 0;

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => AddFeedingRecordModal(petId: petId),
    );

    if (result == null || !mounted) return;

    // 立即更新本地列表
    setState(() {
      _petFeedingRecords.add(Map<String, dynamic>.from(result));
    });

    // 重新加载完整数据以同步
    _loadPetData(petId);
  }

  Future<void> _refreshData() async {
    // 清除历史页缓存，确保数据同步
    final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
    await _foodService.invalidateRecordsCache(dateStr);
    await _loadDataForDate(_selectedDate);
    ref.read(petProvider.notifier).onFoodRecorded();
    // 数据变化可能改变布局规则（如完成首餐后自动退出新用户引导态）
    _reloadHomeLayout();
  }

  /// V6 T13：归属范围切换 → 只重拉数据，不换页面结构（§7.3）
  Future<void> _onMemberScopeChanged() async {
    final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
    await _foodService.invalidateRecordsCache(dateStr);
    await _loadDataForDate(_selectedDate);
  }

  void _onWaterRecorded() {
    ref.read(petProvider.notifier).onFoodRecorded();
  }

  @override
  Widget build(BuildContext context) {
    final currentCalories = _dailySummary?.totalCalories ?? 0.0;
    final remainingCalories = (_targetCalories - currentCalories).round();
    final crowdTag = ref.watch(userProfileProvider).value?.crowdTag ?? '均衡维持';
    // 首页模块布局（后端按用户画像推导 + 用户定制覆盖）
    final homeLayout = ref.watch(homeLayoutProvider);

    return Scaffold(
      backgroundColor: AppColors.backgroundSecondary,
      // 宠物模式保留喂食加号 FAB；人域回对话入口已上移至AppBar右上角（原悬浮聊天FAB冗余，已删）
      floatingActionButton: _selectedPetIndex != null
          ? FloatingActionButton(
              onPressed: _showAddPetFeedingModal,
              backgroundColor: AppColors.primary,
              heroTag: 'pet_feed_fab',
              child: const Icon(LucideIcons.plus, color: Colors.white),
            )
          : null,
      body: SafeArea(
        child: Column(
          children: [
            _buildAppBar(),
            // V6 T13 记录归属范围切换器（人域显示；宠物模式免疫；无成员账号自动隐藏）
            if (_selectedPetIndex == null)
              MemberScopeSwitcher(onChanged: _onMemberScopeChanged),
            // 无宠物用户自动隐藏"我的健康 / 宠物"切换入口
            if (homeLayout.isVisible(HomeModuleId.petSwitcher))
              _buildPetSwitcher(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _refreshData,
                color: AppColors.primary,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: _selectedPetIndex != null
                      ? _buildPetHealthView()
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_isLoading)
                              const Center(child: CircularProgressIndicator())
                            else
                              ..._buildHomeModules(
                                homeLayout,
                                crowdTag,
                                remainingCalories,
                                currentCalories,
                              ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 节气切换通知横幅
  Widget _buildSolarTermChangeBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFFFA726), Color(0xFFFFB74D)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFFFA726).withValues(alpha: 0.3),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          const Icon(LucideIcons.sun, color: Colors.white, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '节气已切换：$_solarTermChanged',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                if (_solarTermWellness != null &&
                    _solarTermWellness!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    _solarTermWellness!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          GestureDetector(
            onTap: () {
              context.push('/wellness');
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text(
                '查看',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () {
              setState(() {
                _solarTermChanged = null;
                _solarTermWellness = null;
              });
            },
            child: const Icon(
              LucideIcons.x,
              color: Colors.white70,
              size: 16,
            ),
          ),
        ],
      ),
    );
  }

  /// 节气预告横幅（提前3天提醒饮食调整）
  Widget _buildUpcomingSolarTermBanner() {
    final name = _upcomingSolarTerm!['name'] as String? ?? '';
    final daysAhead = _upcomingSolarTerm!['days_ahead'] as int? ?? 0;
    final wellness = _upcomingSolarTerm!['wellness'] as String? ?? '';
    final season = _upcomingSolarTerm!['season'] as String? ?? '';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF66BB6A).withValues(alpha: 0.9),
            const Color(0xFF81C784).withValues(alpha: 0.9),
          ],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF66BB6A).withValues(alpha: 0.3),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          const Icon(LucideIcons.calendarClock, color: Colors.white, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$daysAhead天后$season·$name',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                if (wellness.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    '建议提前调整饮食：$wellness',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          GestureDetector(
            onTap: () {
              context.push('/wellness');
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text(
                '查看',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () async {
              final prefs = await SharedPreferences.getInstance();
              final key = '$name$daysAhead';
              await prefs.setString('last_upcoming_solar_term', key);
              setState(() => _upcomingSolarTerm = null);
            },
            child: const Icon(
              LucideIcons.x,
              color: Colors.white70,
              size: 16,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAppBar() {
    final isToday = _isSameDay(_selectedDate, DateTime.now());
    final now = DateTime.now();
    final showMonthYear = _selectedDate.year != now.year ||
        _selectedDate.month != now.month ||
        !isToday;
    final dateText = isToday ? '今天' : DateFormat('M月d日').format(_selectedDate);
    final suffixText =
        showMonthYear ? DateFormat('yyyy年M月').format(_selectedDate) : null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: AppColors.backgroundCard,
      child: Row(
        children: [
          GestureDetector(
            onTap: () => _showDatePicker(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(dateText,
                    style: AppTextStyles.headlineSmall.copyWith(fontSize: 18)),
                const SizedBox(width: 4),
                const Icon(LucideIcons.chevronDown,
                    size: 16, color: AppColors.textSecondary),
              ],
            ),
          ),
          if (suffixText != null) ...[
            const SizedBox(width: 8),
            Text(
              suffixText,
              style: AppTextStyles.bodySmall
                  .copyWith(color: AppColors.textTertiary, fontSize: 10),
            ),
          ],
          const Spacer(),
          if (_streakDays > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFFFA726), Color(0xFFFF7043)],
                ),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(LucideIcons.flame, color: Colors.white, size: 14),
                  const SizedBox(width: 4),
                  Text(
                    '连续 $_streakDays 天',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          // 快速切回 AI 对话页（数据看板 → 对话，PRD D15 对话主入口）
          IconButton(
            onPressed: () => context.go('/'),
            tooltip: '回对话',
            padding: const EdgeInsets.symmetric(horizontal: 8),
            constraints: const BoxConstraints(),
            visualDensity: VisualDensity.compact,
            icon: const Icon(
              LucideIcons.messageCircle,
              size: 18,
              color: AppColors.textSecondary,
            ),
          ),
          // 首页模块编辑入口（我的健康态可用：显示/隐藏模块 + 调整顺序）
          if (_selectedPetIndex == null)
            IconButton(
              onPressed: _openHomeLayoutEditor,
              tooltip: '编辑首页模块',
              padding: const EdgeInsets.symmetric(horizontal: 8),
              constraints: const BoxConstraints(),
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                LucideIcons.slidersHorizontal,
                size: 18,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    );
  }

  /// 打开首页模块管理（显示/隐藏模块 + 调整顺序）
  void _openHomeLayoutEditor() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const HomeLayoutPage()),
    );
  }

  Future<void> _showDatePicker() async {
    final now = DateTime.now();
    final selectedDate = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: now,
      helpText: '选择日期查看记录',
      cancelText: '取消',
      confirmText: '确定',
    );

    if (selectedDate != null && mounted) {
      setState(() => _selectedDate = selectedDate);
      _loadDataForDate(selectedDate);
    }
  }

  Widget _buildCalorieCard(
      int remainingCalories, double currentCalories, String crowdTag) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.backgroundCard,
        borderRadius: BorderRadius.circular(20),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      crowdTag == '减脂'
                          ? '热量预算'
                          : crowdTag == '健身'
                              ? '能量摄入'
                              : '今日热量',
                      style: AppTextStyles.h5),
                  const SizedBox(height: 4),
                  Text(
                      crowdTag == '减脂'
                          ? '今日目标 ${_targetCalories.round()} kcal'
                          : crowdTag == '健身'
                              ? '今日目标 ${_targetCalories.round()} kcal'
                              : '每日目标 ${_targetCalories.round()} kcal',
                      style: AppTextStyles.bodySmall
                          .copyWith(color: AppColors.textSecondary)),
                ],
              ),
              const Spacer(),
              IconButton(
                onPressed: _showEditCalorieGoalDialog,
                icon: const Icon(LucideIcons.edit2, size: 20),
                color: AppColors.textSecondary,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Center(
            child: SizedBox(
              width: 108,
              height: 108,
              child: Stack(
                children: [
                  Container(
                    width: 108,
                    height: 108,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border:
                          Border.all(color: AppColors.borderLight, width: 8),
                    ),
                  ),
                  SizedBox(
                    width: 108,
                    height: 108,
                    child: CircularProgressIndicator(
                      value: currentCalories / _targetCalories > 1.0
                          ? 1.0
                          : currentCalories / _targetCalories,
                      strokeWidth: 8,
                      backgroundColor: Colors.transparent,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        remainingCalories >= 0
                            ? AppColors.primary
                            : AppColors.warning,
                      ),
                    ),
                  ),
                  Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          remainingCalories >= 0
                              ? '$remainingCalories'
                              : '${remainingCalories.abs()}',
                          style: AppTextStyles.numberMedium
                              .copyWith(color: AppColors.textPrimary),
                        ),
                        Text(
                          remainingCalories >= 0 ? '剩余 kcal' : '超出 kcal',
                          style: AppTextStyles.bodySmall.copyWith(
                            color: remainingCalories >= 0
                                ? AppColors.textTertiary
                                : AppColors.warning,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          _buildMacroNutrientsCard(),
        ],
      ),
    );
  }

  Widget _buildFavoriteMealsSection() {
    return _FoldSection(
      icon: LucideIcons.star,
      color: const Color(0xFFF59E0B),
      title: '常用餐食',
      subtitle: '${_favoriteMeals.length} 个常吃，点按可快捷记录',
      trailing: GestureDetector(
        onTap: () async {
          final pick = await Navigator.of(context).push<SavedMealPick>(
            MaterialPageRoute(
              builder: (_) => const SavedMealsPage(selectMealTypeFirst: true),
            ),
          );
          if (pick == null || !mounted) return;

          // 餐次与可选消费金额/来源已在弹窗内一并填写，直接按结果生成记录
          setState(() {
            _pendingCostAmount = pick.costAmount;
            _pendingCostSource = pick.costSource;
          });
          await _createFoodRecordFromSavedMeal(
              pick.meal, pick.mealName, pick.mealType);
        },
        child: Text('查看全部',
            style: AppTextStyles.bodySmall
                .copyWith(color: AppColors.primary, fontSize: 12)),
      ),
      child: SizedBox(
        height: 90,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _favoriteMeals.length,
          separatorBuilder: (_, __) => const SizedBox(width: 10),
          itemBuilder: (context, index) {
            final meal = _favoriteMeals[index];
            return _buildFavoriteMealCard(meal);
          },
        ),
      ),
    );
  }

  Widget _buildFavoriteMealCard(SavedMeal meal) {
    final cal = meal.nutrition?.calories.round() ?? 0;
    return GestureDetector(
      onTap: () => _quickAddFromSavedMeal(meal),
      child: Container(
        width: 130,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.backgroundCard,
          borderRadius: BorderRadius.circular(14),
          boxShadow: AppColors.lightShadow,
          border: Border.all(color: AppColors.primaryWithOpacity(0.08)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              meal.mealName,
              style:
                  AppTextStyles.bodySmall.copyWith(fontWeight: FontWeight.w600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            if (meal.category != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: AppColors.primaryWithOpacity(0.08),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  meal.categoryDisplayName,
                  style: const TextStyle(
                    fontSize: 10,
                    color: AppColors.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(LucideIcons.zap,
                    size: 12, color: AppColors.caloriesColor),
                const SizedBox(width: 3),
                Text('$cal kcal',
                    style: AppTextStyles.numberXSmall.copyWith(
                      color: AppColors.caloriesColor,
                      fontWeight: FontWeight.bold,
                    )),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _quickAddFromSavedMeal(SavedMeal meal) async {
    // 判断当前时间段对应的餐次（口径与后端 record_food._infer_meal_type 一致）
    final hour = DateTime.now().hour;
    int mealType;
    if (hour >= 5 && hour < 10) {
      mealType = 1; // 早餐
    } else if (hour >= 10 && hour < 15) {
      mealType = 2; // 午餐
    } else if (hour >= 15 && hour < 17) {
      mealType = 4; // 加餐
    } else if (hour >= 17 && hour < 21) {
      mealType = 3; // 晚餐
    } else {
      mealType = 5; // 夜宵
    }

    final mealNames = ['早餐', '午餐', '晚餐', '加餐', '夜宵'];

    // 显示消费输入对话框
    await _showCostInputDialog(
      mealName: meal.mealName,
      onConfirm: (costAmount, costSource) async {
        // 设置待处理的消费信息
        setState(() {
          _pendingCostAmount = costAmount;
          _pendingCostSource = costSource;
        });

        // 创建记录
        await _createFoodRecordFromSavedMeal(
          meal,
          mealNames[mealType - 1],
          mealType,
          DateTime.now().toIso8601String(),
        );
      },
    );
  }

  /// 显示消费输入对话框
  Future<void> _showCostInputDialog({
    required String mealName,
    required Function(double? costAmount, String? costSource) onConfirm,
  }) async {
    double? costAmount;
    String? costSource;
    final amountController = TextEditingController();
    final sourceController = TextEditingController();

    final commonSources = ['外卖', '食堂', '餐厅', '自制', '便利店', '其他'];

    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('记录 $mealName'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('消费金额（可选）', style: AppTextStyles.bodyMedium),
                const SizedBox(height: 8),
                TextField(
                  controller: amountController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    hintText: '请输入消费金额',
                    prefixText: '¥ ',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) {
                    costAmount = double.tryParse(value);
                  },
                ),
                const SizedBox(height: 16),
                const Text('消费来源（可选）', style: AppTextStyles.bodyMedium),
                const SizedBox(height: 8),
                TextField(
                  controller: sourceController,
                  decoration: const InputDecoration(
                    hintText: '请输入消费来源',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) {
                    costSource = value.trim().isEmpty ? null : value.trim();
                  },
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: commonSources.map((source) {
                    return GestureDetector(
                      onTap: () {
                        setState(() {
                          sourceController.text = source;
                          costSource = source;
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: sourceController.text == source
                              ? AppColors.primary.withValues(alpha: 0.1)
                              : AppColors.backgroundSecondary,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: sourceController.text == source
                                ? AppColors.primary
                                : AppColors.borderLight,
                          ),
                        ),
                        child: Text(
                          source,
                          style: AppTextStyles.caption.copyWith(
                            color: sourceController.text == source
                                ? AppColors.primary
                                : AppColors.textPrimary,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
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
              onPressed: () {
                Navigator.pop(context);
                onConfirm(costAmount, costSource);
              },
              child: const Text('确认'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFoodIntakeSection() {
    final meals = [
      {
        'name': '早餐',
        'icon': LucideIcons.coffee,
        'gradient': AppColors.breakfastGradient,
        'type': 1
      },
      {
        'name': '午餐',
        'icon': LucideIcons.salad,
        'gradient': AppColors.lunchGradient,
        'type': 2
      },
      {
        'name': '加餐',
        'icon': LucideIcons.croissant,
        'gradient': AppColors.snackGradient,
        'type': 4
      },
      {
        'name': '晚餐',
        'icon': LucideIcons.moon,
        'gradient': AppColors.dinnerGradient,
        'type': 3
      },
      {
        'name': '夜宵',
        'icon': LucideIcons.cookie,
        'gradient': AppColors.lateNightGradient,
        'type': 5
      },
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('食物摄入', style: AppTextStyles.h5),
        const SizedBox(height: 16),
        ...meals.map((meal) => _buildMealItem(
              meal['name'] as String? ?? '',
              meal['icon'] as IconData,
              meal['gradient'] as LinearGradient,
              meal['type'] as int,
            )),
      ],
    );
  }

  Widget _buildMealItem(
      String name, IconData icon, LinearGradient gradient, int mealType) {
    final mealRecords =
        _todayRecords.where((record) => record.mealType == mealType).toList();
    final mealCalories = mealRecords.fold<double>(
      0.0,
      (sum, record) {
        final calories = record.nutritionDetail?.calories ??
            record.analysisResult?.nutritionFacts?.totalCalories ??
            0.0;
        return sum + calories;
      },
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.backgroundCard,
        borderRadius: BorderRadius.circular(16),
        boxShadow: AppColors.lightShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 餐次标题行
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  gradient: gradient,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: AppColors.textInverse, size: 20),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                        style: AppTextStyles.bodyMedium
                            .copyWith(fontWeight: FontWeight.w500)),
                    if (mealRecords.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(LucideIcons.zap,
                              size: 14, color: AppColors.caloriesColor),
                          const SizedBox(width: 3),
                          Text('${mealCalories.round()} kcal',
                              style: AppTextStyles.numberXSmall.copyWith(
                                  color: AppColors.caloriesColor,
                                  fontWeight: FontWeight.bold)),
                          const SizedBox(width: 8),
                          Text('${mealRecords.length} 项',
                              style: AppTextStyles.bodySmall
                                  .copyWith(color: AppColors.textTertiary)),
                        ],
                      ),
                    ] else ...[
                      const SizedBox(height: 4),
                      Text('还没有记录',
                          style: AppTextStyles.bodySmall
                              .copyWith(color: AppColors.textTertiary)),
                    ],
                  ],
                ),
              ),
              GestureDetector(
                onTap: () => _showFoodRecordModal(name),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppColors.primarySurface,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(LucideIcons.plus,
                          size: 16, color: AppColors.primary),
                      const SizedBox(width: 4),
                      Text('记录',
                          style: AppTextStyles.labelMedium
                              .copyWith(color: AppColors.primary)),
                    ],
                  ),
                ),
              ),
            ],
          ),
          // 内联食物记录列表
          if (mealRecords.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Divider(height: 1, color: AppColors.borderLight),
            const SizedBox(height: 8),
            ...mealRecords.map((record) => _buildInlineMealRecord(record)),
          ],
        ],
      ),
    );
  }

  Widget _buildInlineMealRecord(FoodRecord record) {
    // 优先使用 nutritionDetail（后端存储的真实营养数据），其次 analysisResult
    final calories = record.nutritionDetail?.calories ??
        record.analysisResult?.nutritionFacts?.totalCalories ??
        0.0;
    final protein = record.nutritionDetail?.protein ??
        record.analysisResult?.nutritionFacts?.macronutrients.protein ??
        0.0;
    final fat = record.nutritionDetail?.fat ??
        record.analysisResult?.nutritionFacts?.macronutrients.fat ??
        0.0;
    final carbs = record.nutritionDetail?.carbohydrates ??
        record.analysisResult?.nutritionFacts?.macronutrients.carbohydrates ??
        0.0;

    // 格式化就餐时间
    String? timeText;
    if (record.recordTime != null && record.recordTime!.isNotEmpty) {
      try {
        final timeParts = record.recordTime!.split(':');
        if (timeParts.length >= 2) {
          timeText = '${timeParts[0]}:${timeParts[1]}';
        }
      } catch (_) {}
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          // 食物图片或图标
          if (record.imageUrl != null && record.imageUrl!.isNotEmpty)
            Container(
              width: 40,
              height: 40,
              margin: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: AppColors.backgroundTertiary),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(
                  record.imageUrl!,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Container(
                    color: AppColors.backgroundTertiary,
                    child: const Icon(LucideIcons.image,
                        color: AppColors.textHint, size: 18),
                  ),
                ),
              ),
            )
          else
            Container(
              width: 40,
              height: 40,
              margin: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: AppColors.backgroundTertiary),
              child: const Icon(LucideIcons.utensils,
                  color: AppColors.textHint, size: 18),
            ),
          // 食物名称和营养信息
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                          (record.foodName != null &&
                                  record.foodName!.isNotEmpty)
                              ? record.foodName!
                              : '未命名食物',
                          style: AppTextStyles.bodySmall
                              .copyWith(fontWeight: FontWeight.w500),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ),
                    if (timeText != null) ...[
                      const SizedBox(width: 4),
                      const Icon(LucideIcons.clock,
                          size: 11, color: AppColors.textTertiary),
                      const SizedBox(width: 1),
                      Text(timeText,
                          style: AppTextStyles.bodySmall.copyWith(
                              color: AppColors.textTertiary, fontSize: 10)),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: 4,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('${calories.round()}kcal',
                        style: AppTextStyles.numberXSmall.copyWith(
                            color: AppColors.caloriesColor,
                            fontWeight: FontWeight.w600,
                            fontSize: 10)),
                    if (protein > 0)
                      Text('蛋白${protein.round()}g',
                          style: AppTextStyles.numberXSmall.copyWith(
                              color: AppColors.proteinColor, fontSize: 9)),
                    if (carbs > 0)
                      Text('碳水${carbs.round()}g',
                          style: AppTextStyles.numberXSmall.copyWith(
                              color: AppColors.carbsColor, fontSize: 9)),
                    if (fat > 0)
                      Text('脂肪${fat.round()}g',
                          style: AppTextStyles.numberXSmall.copyWith(
                              color: AppColors.fatColor, fontSize: 9)),
                    if (record.cost != null && record.cost! > 0)
                      Text('¥${record.cost!.toStringAsFixed(1)}',
                          style: AppTextStyles.numberXSmall.copyWith(
                              color: const Color(0xFFF57F17),
                              fontWeight: FontWeight.w600,
                              fontSize: 10)),
                  ],
                ),
              ],
            ),
          ),
          // 编辑和删除按钮
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onTap: () => _editFoodRecordName(record),
                child: const Icon(LucideIcons.edit2,
                    size: 14, color: AppColors.info),
              ),
              const SizedBox(height: 4),
              GestureDetector(
                onTap: () => _deleteFoodRecord(record),
                child: const Icon(LucideIcons.trash2,
                    size: 14, color: AppColors.error),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _editFoodRecordName(FoodRecord record) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) =>
          _FoodNameDialog(initialValue: record.foodName ?? ''),
    );
    if (result != null && result != record.foodName) {
      try {
        final updateData = FoodRecordCreate(
          recordDate: record.recordDate,
          mealType: record.mealType,
          foodName: result,
          description: record.description ?? '',
          imageUrl: record.imageUrl,
        );
        final updateResult =
            await _foodService.updateFoodRecord(record.id, updateData);
        if (updateResult.success && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('食物名称已更新为: $result'),
              backgroundColor: AppColors.success));
          _refreshData();
        } else if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('更新失败: ${updateResult.message}'),
              backgroundColor: AppColors.error));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('更新失败: $e'),
              backgroundColor: AppColors.error));
        }
      }
    }
  }

  Future<void> _deleteFoodRecord(FoodRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除食物记录', style: AppTextStyles.h5),
        content: Text('确定要删除"${record.foodName ?? '未命名食物'}"吗？此操作不可撤销。',
            style: AppTextStyles.bodyMedium),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final result = await _foodService.deleteFoodRecord(record.id);
      if (result.success || result.notFound) {
        final today = DateTime.now();
        final dateString =
            '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
        await _foodService.invalidateRecordsCache(dateString);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(result.notFound ? '记录已不存在，已从列表移除' : '食物记录已删除'),
            backgroundColor: AppColors.success));
        _refreshData();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('删除失败: ${result.message}'),
            backgroundColor: AppColors.error));
      }
    }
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
          // 保存消费数据
          _pendingCostAmount = cost;
          _pendingCostSource = sourceTag;
          _handleRecordMethod(method, mealName);
        },
      ),
    );
  }

  void _handleRecordMethod(String method, String mealName) {
    if (mealName == '早餐' ||
        mealName == '午餐' ||
        mealName == '晚餐' ||
        mealName == '加餐' ||
        mealName == '夜宵') {
      final mealType = _getMealTypeFromName(mealName);
      _showTimePicker(method, mealName, mealType);
    } else {
      _showTimePickerForOther(method, mealName);
    }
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

  Future<void> _showTimePickerForOther(String method, String mealName) async {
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
      Navigator.push(
        context,
        MaterialPageRoute(
            builder: (context) => MealSelectionPage(recordMethod: method)),
      ).then((result) {
        if (result != null) {
          _executeRecordMethod(method, result['mealName'] as String? ?? '',
              result['mealType'] as int, selectedTime.toIso8601String());
        }
      });
    }
  }

  Future<void> _executeRecordMethod(
      String method, String mealName, int mealType,
      [String? recordTime]) async {
    // V6 T13：确定本次记录归属
    // - "我" → 不传 member_id（现状行为）
    // - 成员 scope → 传该成员 id
    // - "全家"（只读聚合）→ 强制先选成员（默认上次那位），取消则不进入记录
    final membersState = ref.read(familyMembersProvider);
    int? recordMemberId;
    if (!membersState.hasNoMembers) {
      if (membersState.scope.kind == MemberScopeKind.member) {
        recordMemberId = membersState.scope.memberId;
      } else if (membersState.scope.isFamily) {
        recordMemberId = await _pickRecordMember();
        if (recordMemberId == null) return;
      }
    }
    if (recordMemberId != null) {
      ref
          .read(familyMembersProvider.notifier)
          .setLastRecordMember(recordMemberId);
    }

    final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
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
                      costSource: _pendingCostSource,
                      recordMemberId: recordMemberId,
                    ))).then((_) {
          _clearPendingCost();
          _refreshData();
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
                      costSource: _pendingCostSource,
                      recordMemberId: recordMemberId,
                    ))).then((result) {
          _clearPendingCost();
          if (result == true) _refreshData();
        });
        break;
      case 'voice_record':
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => VoiceRecordPage(
              mealName: mealName,
              mealType: mealType,
              recordDate: dateStr,
              recordTime: recordTime,
              costAmount: _pendingCostAmount,
              costSource: _pendingCostSource,
              recordMemberId: recordMemberId,
            ),
          ),
        ).then((result) {
          _clearPendingCost();
          if (result == true) _refreshData();
        });
        break;
      case 'saved_meals':
        await _navigateToSavedMeals(mealName, mealType, recordTime);
        _clearPendingCost();
        break;
    }
  }

  /// 记录归属成员选择（从"全家"进入记录时强制调用；A6：一次点选 ≤2 步）
  ///
  /// 返回成员 id；选"记给我自己"返回 0；取消返回 null。
  /// 无成员账号不会走到这里（调用方已排除）。
  Future<int?> _pickRecordMember() async {
    final membersState = ref.read(familyMembersProvider);
    final active = membersState.activeMembers;
    int? picked = membersState.lastRecordMemberId; // 默认上次那位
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
                      leading: CircleAvatar(
                        radius: 16,
                        backgroundColor: AppColors.primary.withValues(alpha: 0.12),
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
              onPressed: picked == null
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return null;
    return picked == 0 ? 0 : picked;
  }

  /// V6 T13：饮水记录归属解析（WaterIntakeWidget 记录前回调）
  /// 返回 0=本人（不传 member_id）；>0=成员 id；null=取消本次记录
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
      final id = await _pickRecordMember();
      if (id != null) {
        ref.read(familyMembersProvider.notifier).setLastRecordMember(id);
      }
      return id;
    }
    return 0;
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

  void _clearPendingCost() {
    _pendingCostAmount = null;
    _pendingCostSource = null;
  }

  Future<void> _createFoodRecordFromSavedMeal(
      SavedMeal meal, String mealName, int mealType,
      [String? recordTime]) async {
    try {
      final foodService = FoodService();
      final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);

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

      final result = await foodService.createFoodRecord(record);
      if (result.success && result.data != null) {
        if (meal.nutrition != null) {
          try {
            await foodService.addNutritionDetail(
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

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('${meal.mealName} 已记录到$mealName'),
              backgroundColor: AppColors.success,
            ),
          );
        }
        _refreshData();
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

  int _getMealTypeFromName(String mealName) {
    switch (mealName) {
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
        return 1;
    }
  }

  /// 拍体检报告大按钮（首页顶部，最显眼位置）
  /// 按布局配置渲染首页模块：顺序 / 可见性 / 变体（如体检入口 compact）全部由后端下发
  List<Widget> _buildHomeModules(
    HomeLayout layout,
    String crowdTag,
    int remainingCalories,
    double currentCalories,
  ) {
    final builders = <String, Widget Function()>{
      HomeModuleId.crowdTag: () => _buildCrowdTagHighlight(crowdTag),
      HomeModuleId.examEntry: () =>
          layout.variantOf(HomeModuleId.examEntry) == 'compact'
              ? _buildExamEntryCompact()
              : _buildExamReportButton(),
      HomeModuleId.calorie: () =>
          _buildCalorieCard(remainingCalories, currentCalories, crowdTag),
      HomeModuleId.water: () => WaterIntakeWidget(
            onTapDetails: () {},
            onWaterRecorded: _onWaterRecorded,
            selectedDate: _selectedDate,
            collapsible: true,
            initiallyCollapsed: true,
            resolveRecordMember: _resolveWaterRecordMember,
          ),
      // 节气相关（横幅 + 今日节气卡，默认收起的折叠区）
      HomeModuleId.solarTerm: () => _FoldSection(
            icon: LucideIcons.leaf,
            color: const Color(0xFF43A047),
            title: '节气养生',
            subtitle:
                '${SolarTermTodayWidget.getCurrentSolarTermName()} · 应季养生建议',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_solarTermChanged != null) ...[
                  _buildSolarTermChangeBanner(),
                  const SizedBox(height: 12),
                ],
                if (_upcomingSolarTerm != null) ...[
                  _buildUpcomingSolarTermBanner(),
                  const SizedBox(height: 12),
                ],
                SolarTermTodayWidget(
                  onTapDetails: () => context.push('/wellness'),
                  crowdTag: crowdTag,
                ),
              ],
            ),
          ),
      HomeModuleId.cost: () => _buildCostOverviewCard(),
      HomeModuleId.favorites: () => _favoriteMeals.isNotEmpty
          ? _buildFavoriteMealsSection()
          : const SizedBox.shrink(),
      HomeModuleId.foodIntake: () => _buildFoodIntakeSection(),
      // ---------- 新用户引导卡（完成后由后端信号自动隐藏）----------
      HomeModuleId.onboardingPreference: () => _buildOnboardingCard(
            icon: LucideIcons.slidersHorizontal,
            color: const Color(0xFF7C4DFF),
            title: '让首页更懂你',
            subtitle: '回答几个小问题，首页更贴合你的日常',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HomePreferencePage()),
            ).then((_) => _reloadHomeLayout()),
          ),
      HomeModuleId.onboardingRecord: () => _buildOnboardingCard(
            icon: LucideIcons.camera,
            color: AppColors.primary,
            title: '记录第一餐',
            subtitle: '拍一张或说一句话，AI 自动算出营养',
            onTap: () => _showFoodRecordModal(_currentMealName()),
          ),
      HomeModuleId.onboardingProfile: () => _buildOnboardingCard(
            icon: LucideIcons.userCheck,
            color: const Color(0xFF1E88E5),
            title: '完善健康档案',
            subtitle: '填好身高体重和目标，热量建议才准确',
            onTap: () {
              showModalBottomSheet(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => ProfileEditSheet(
                  userProfile: ref.read(userProfileProvider).value,
                ),
              ).then((_) => _reloadHomeLayout());
            },
          ),
      HomeModuleId.onboardingConstitution: () => _buildOnboardingCard(
            icon: LucideIcons.clipboardCheck,
            color: const Color(0xFF43A047),
            title: '体质自测',
            subtitle: '9 道题测出体质，解锁应季养生建议',
            onTap: () => context
                .push('/constitution-quiz')
                .then((_) => _reloadHomeLayout()),
          ),
      HomeModuleId.onboardingAddPet: () => _buildOnboardingCard(
            icon: LucideIcons.bone,
            color: const Color(0xFFFB8C00),
            title: '添加宠物',
            subtitle: '给毛孩子建立健康档案（可选）',
            onTap: () =>
                context.push('/add-pet').then((_) => _reloadHomeLayout()),
          ),
    };

    final widgets = <Widget>[];
    for (final id in layout.order) {
      if (id == HomeModuleId.petSwitcher) continue; // 顶部固定区单独渲染
      if (!layout.isVisible(id)) continue;
      final builder = builders[id];
      if (builder == null) continue;
      widgets.add(builder());
      widgets.add(const SizedBox(height: 14));
    }
    return widgets;
  }

  /// 重新拉取首页布局（完成引导动作后卡片自动隐藏、模式可能切换）
  void _reloadHomeLayout() {
    ref.read(homeLayoutProvider.notifier).reload();
  }

  /// 当前时段对应的餐次名（用于"记录第一餐"引导卡）
  String _currentMealName() {
    final hour = DateTime.now().hour;
    if (hour < 10) return '早餐';
    if (hour < 15) return '午餐';
    if (hour < 21) return '晚餐';
    return '加餐';
  }

  /// 新用户引导卡（统一样式）
  Widget _buildOnboardingCard({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 18, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: const TextStyle(
                          fontSize: 11, color: AppColors.textTertiary)),
                ],
              ),
            ),
            Icon(LucideIcons.chevronRight, size: 18, color: color),
          ],
        ),
      ),
    );
  }

  /// 体检报告紧凑入口：无体检记录时替代大按钮，避免首屏被占位
  Widget _buildExamEntryCompact() {
    return GestureDetector(
      onTap: () {
        // 语音引导：老年人不识字，点击前先读出操作说明
        _ttsService.speak('请把体检报告平放在桌面上，保证光线充足，然后拍摄照片。').catchError((_) {});
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ExamUploadPage()),
        ).then((_) => _refreshData());
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFE8F2FD),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Row(
          children: [
            Icon(Icons.camera_alt, size: 18, color: Color(0xFF1E88E5)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                '拍体检报告，AI 自动识别指标',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1565C0)),
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: Color(0xFF1E88E5)),
          ],
        ),
      ),
    );
  }

  Widget _buildExamReportButton() {
    return GestureDetector(
      onTap: () {
        // 语音引导：老年人不识字，点击前先读出操作说明
        _ttsService.speak('请把体检报告平放在桌面上，保证光线充足，然后拍摄照片。').catchError((_) {});
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ExamUploadPage()),
        ).then((_) => _refreshData());
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF1E88E5), Color(0xFF42A5F5)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF1E88E5).withValues(alpha: 0.3),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(14),
              ),
              child:
                  const Icon(Icons.camera_alt, color: Colors.white, size: 26),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '拍体检报告',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    '拍完 AI 自动识别日期和指标',
                    style: TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.volume_up,
                          size: 13, color: Colors.white70),
                      const SizedBox(width: 4),
                      Text(
                        '点击可语音引导拍照',
                        style: TextStyle(
                            fontSize: 11,
                            color: Colors.white.withValues(alpha: 0.85)),
                      ),
                    ],
                  ),
                  FutureBuilder<String>(
                    future: _getLastExamOwner(),
                    builder: (context, snapshot) {
                      final owner = snapshot.data ?? '';
                      if (owner.isEmpty) return const SizedBox.shrink();
                      return Text(
                        '最近：$owner',
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white70),
                      );
                    },
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, color: Colors.white70, size: 20),
          ],
        ),
      ),
    );
  }

  /// 读取上次体检拍摄对象与月份（由上传页写入 SharedPreferences，按登录账号隔离）
  /// 返回 "妈妈 · 2026-08" 形式
  Future<String> _getLastExamOwner() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final userId = ref.read(currentUserProvider)?.id ?? 0;
      final owner = prefs.getString('last_exam_owner_name_$userId') ?? '';
      if (owner.isEmpty) return '';
      final date = prefs.getString('last_exam_owner_date_$userId');
      if (date == null || date.isEmpty) return owner;
      return '$owner · $date';
    } catch (_) {
      return '';
    }
  }

  /// 根据人群标签显示差异化高亮卡片
  Widget _buildCrowdTagHighlight(String crowdTag) {
    if (crowdTag == '减脂') {
      final currentCalories = _dailySummary?.totalCalories ?? 0.0;
      final deficit = (_targetCalories - currentCalories).round();
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFFF6B6B), Color(0xFFFF8E8E)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            const Icon(LucideIcons.flame, color: Colors.white, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('热量余额',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Colors.white)),
                  const SizedBox(height: 2),
                  Text(
                    deficit > 0 ? '还需消耗 $deficit kcal 达到目标' : '已达成今日减脂目标！',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                deficit > 0 ? '$deficit' : '0',
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Colors.white),
              ),
            ),
          ],
        ),
      );
    } else if (crowdTag == '健身') {
      final protein = _dailySummary?.totalProtein ?? 0.0;
      final targetProtein = _targetProtein;
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF4ECDC4), Color(0xFF6EE7DE)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            const Icon(LucideIcons.dumbbell, color: Colors.white, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('蛋白质摄入',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Colors.white)),
                  const SizedBox(height: 2),
                  Text(
                    '今日已摄入 ${protein.round()}g / 目标 ${targetProtein.round()}g',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${protein.round()}g',
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Colors.white),
              ),
            ),
          ],
        ),
      );
    } else {
      // 普通或养生：均衡展示三大营养素比例
      final protein = _dailySummary?.totalProtein ?? 0.0;
      final carbs = _dailySummary?.totalCarbohydrates ?? 0.0;
      final fat = _dailySummary?.totalFat ?? 0.0;
      final total = protein + carbs + fat;
      final proteinPct =
          total > 0 ? (protein * 4 / (total * 4) * 100).round() : 0;
      final carbsPct = total > 0 ? (carbs * 4 / (total * 4) * 100).round() : 0;
      final fatPct = total > 0 ? (fat * 9 / (total * 4) * 100).round() : 0;

      // 判断均衡度
      final isBalanced = proteinPct >= 10 &&
          proteinPct <= 35 &&
          carbsPct >= 45 &&
          carbsPct <= 65 &&
          fatPct >= 20 &&
          fatPct <= 35;
      final statusText = total == 0
          ? '今日尚未记录饮食'
          : isBalanced
              ? '三大营养素比例均衡'
              : '营养素比例有待调整';

      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF2BAF74), Color(0xFF4ECDC4)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Icon(
                  total == 0
                      ? LucideIcons.utensils
                      : isBalanced
                          ? LucideIcons.checkCircle2
                          : LucideIcons.alertCircle,
                  color: Colors.white,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('均衡饮食',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Colors.white)),
                      const SizedBox(height: 2),
                      Text(statusText,
                          style: const TextStyle(
                              fontSize: 12, color: Colors.white70)),
                    ],
                  ),
                ),
              ],
            ),
            if (total > 0) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _buildMacroBar(
                        '蛋白质', proteinPct, 15, 35, const Color(0xFF4FC3F7)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildMacroBar(
                        '碳水', carbsPct, 45, 65, const Color(0xFFFFB74D)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildMacroBar(
                        '脂肪', fatPct, 20, 35, const Color(0xFFEF5350)),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// 营养素比例条
  Widget _buildMacroBar(
      String label, int pct, int minTarget, int maxTarget, Color color) {
    final inRange = pct >= minTarget && pct <= maxTarget;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(fontSize: 10, color: Colors.white70)),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: (pct / 100).clamp(0.0, 1.0),
            backgroundColor: Colors.white24,
            valueColor: AlwaysStoppedAnimation<Color>(
              inRange ? Colors.white : color,
            ),
            minHeight: 6,
          ),
        ),
        const SizedBox(height: 2),
        Text('$pct%',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: inRange ? Colors.white : color)),
      ],
    );
  }

  Future<void> _showEditCalorieGoalDialog() async {
    final result = await showDialog<double>(
      context: context,
      builder: (context) =>
          _CalorieGoalDialog(initialValue: _targetCalories.round().toString()),
    );
    if (result != null) {
      // 保存到用户资料，确保数据持久化
      try {
        final success =
            await ref.read(userProfileProvider.notifier).updateUserProfile(
                  UserProfileUpdateRequest(targetCalories: result.round()),
                );
        if (success) {
          setState(() => _targetCalories = result);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('卡路里目标已设置为 ${result.round()} kcal'),
            backgroundColor: AppColors.success,
          ));
        } else {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('保存失败，请稍后重试'),
            backgroundColor: AppColors.error,
          ));
        }
      } catch (e) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('保存失败，请稍后重试'),
          backgroundColor: AppColors.error,
        ));
      }
    }
  }

  Widget _buildMacroNutrientsCard() {
    final protein = _dailySummary?.totalProtein ?? 0.0;
    final carbs = _dailySummary?.totalCarbohydrates ?? 0.0;
    final fat = _dailySummary?.totalFat ?? 0.0;
    final totalCalories = _dailySummary?.totalCalories ?? 0.0;
    // 其他营养素热量（膳食纤维、糖醇等）
    final otherCal = (totalCalories - protein * 4 - carbs * 4 - fat * 9)
        .clamp(0.0, double.infinity);
    final targetProtein = _targetProtein;
    final targetCarbs = _targetCarbs;
    final targetFat = _targetFat;

    // 获取人群标签
    final userProfile = ref.watch(userProfileProvider).value;
    final crowdTag = userProfile?.crowdTag ?? '均衡维持';

    // 根据人群标签决定展示顺序
    List<Map<String, dynamic>> nutrientList;
    if (crowdTag == '健身') {
      // 健身：蛋白质优先
      nutrientList = [
        {
          'name': '蛋白质',
          'current': protein,
          'target': targetProtein,
          'color': AppColors.proteinColor,
          'highlight': true
        },
        {
          'name': '碳水化合物',
          'current': carbs,
          'target': targetCarbs,
          'color': AppColors.carbsColor,
          'highlight': false
        },
        {
          'name': '脂肪',
          'current': fat,
          'target': targetFat,
          'color': AppColors.fatColor,
          'highlight': false
        },
      ];
    } else if (crowdTag == '减脂') {
      // 减脂：碳水控制优先
      nutrientList = [
        {
          'name': '碳水化合物',
          'current': carbs,
          'target': targetCarbs,
          'color': AppColors.carbsColor,
          'highlight': true
        },
        {
          'name': '蛋白质',
          'current': protein,
          'target': targetProtein,
          'color': AppColors.proteinColor,
          'highlight': false
        },
        {
          'name': '脂肪',
          'current': fat,
          'target': targetFat,
          'color': AppColors.fatColor,
          'highlight': false
        },
      ];
    } else {
      // 普通/养生：均衡展示
      nutrientList = [
        {
          'name': '蛋白质',
          'current': protein,
          'target': targetProtein,
          'color': AppColors.proteinColor,
          'highlight': false
        },
        {
          'name': '碳水化合物',
          'current': carbs,
          'target': targetCarbs,
          'color': AppColors.carbsColor,
          'highlight': false
        },
        {
          'name': '脂肪',
          'current': fat,
          'target': targetFat,
          'color': AppColors.fatColor,
          'highlight': false
        },
      ];
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.backgroundCard,
        borderRadius: BorderRadius.circular(16),
        boxShadow: AppColors.lightShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(
                () => _macroNutrientsExpanded = !_macroNutrientsExpanded),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                      crowdTag == '健身'
                          ? '今日营养重点'
                          : crowdTag == '减脂'
                              ? '热量来源分析'
                              : '今日宏观营养素',
                      style: AppTextStyles.h5),
                ),
                AnimatedRotation(
                  turns: _macroNutrientsExpanded ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: const Icon(LucideIcons.chevronDown,
                      size: 18, color: AppColors.textTertiary),
                ),
              ],
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: _macroNutrientsExpanded
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 营养素比例环形图
                        if (protein + carbs + fat > 0) ...[
                          Center(
                            child: SizedBox(
                              height: 88,
                              width: 88,
                              child: CustomPaint(
                                painter: _MacroDonutPainter(
                                  protein: protein,
                                  carbs: carbs,
                                  fat: fat,
                                  totalCalories: totalCalories,
                                  proteinColor: AppColors.proteinColor,
                                  carbsColor: AppColors.carbsColor,
                                  fatColor: AppColors.fatColor,
                                ),
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '${totalCalories.round()}',
                                        style: AppTextStyles.numberMedium
                                            .copyWith(
                                                color: AppColors.textPrimary),
                                      ),
                                      Text('kcal',
                                          style: AppTextStyles.bodySmall
                                              .copyWith(
                                                  color:
                                                      AppColors.textTertiary)),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          // 图例
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 16,
                            runSpacing: 4,
                            children: [
                              _buildLegend(
                                  '蛋白质', protein, AppColors.proteinColor),
                              _buildLegend('碳水', carbs, AppColors.carbsColor),
                              _buildLegend('脂肪', fat, AppColors.fatColor),
                              if (otherCal > 0)
                                _buildOtherLegend(totalCalories, otherCal),
                            ],
                          ),
                          const SizedBox(height: 8),
                        ],
                        ...nutrientList.map((n) => Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _buildNutrientProgress(
                                n['name'] as String? ?? '',
                                (n['current'] as num?)?.toDouble() ?? 0,
                                (n['target'] as num?)?.toDouble() ?? 0,
                                n['color'] as Color? ?? AppColors.primary,
                                isHighlight: n['highlight'] as bool? ?? false,
                              ),
                            )),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _buildLegend(String label, double value, Color color) {
    // 按热量贡献计算百分比：蛋白质 4cal/g，碳水 4cal/g，脂肪 9cal/g
    final totalCal = _dailySummary?.totalCalories ?? 0;
    final calValue = label == '脂肪' ? value * 9 : value * 4;
    final percent = totalCal > 0 ? (calValue / totalCal * 100).round() : 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text('$label $percent%',
            style: AppTextStyles.bodySmall
                .copyWith(color: AppColors.textSecondary)),
      ],
    );
  }

  Widget _buildOtherLegend(double totalCal, double otherCal) {
    final percent = totalCal > 0 ? (otherCal / totalCal * 100).round() : 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
                color: AppColors.textTertiary, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text('其他 $percent%',
            style: AppTextStyles.bodySmall
                .copyWith(color: AppColors.textSecondary)),
      ],
    );
  }

  Widget _buildNutrientProgress(
      String name, double current, double target, Color color,
      {bool isHighlight = false}) {
    final progress = target > 0 ? (current / target).clamp(0.0, 1.0) : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Text(name,
                    style: AppTextStyles.bodyMedium.copyWith(
                        fontWeight:
                            isHighlight ? FontWeight.w700 : FontWeight.w500,
                        color: isHighlight ? color : AppColors.textPrimary)),
                if (isHighlight) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text('重点关注',
                        style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w600,
                            color: color)),
                  ),
                ],
              ],
            ),
            Text('${current.round()}g / ${target.round()}g',
                style: AppTextStyles.bodySmall.copyWith(
                    color: isHighlight ? color : AppColors.textSecondary,
                    fontWeight:
                        isHighlight ? FontWeight.w600 : FontWeight.normal)),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          height: isHighlight ? 10 : 8,
          decoration: BoxDecoration(
              color: AppColors.backgroundTertiary,
              borderRadius: BorderRadius.circular(isHighlight ? 5 : 4)),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: progress,
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                    colors: [color, color.withValues(alpha: 0.7)]),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 消费概览卡片
  Widget _buildCostOverviewCard() {
    // 计算今日消费（从今日记录中汇总）
    final todayCost = _todayRecords.fold<double>(
      0.0,
      (sum, record) => sum + (record.cost ?? 0.0),
    );

    final weekCost = _weekCostStats?.totalCost ?? 0.0;

    return _FoldSection(
      icon: LucideIcons.wallet,
      color: const Color(0xFF2BAF74),
      title: '消费概览',
      subtitle: '今日 ¥${todayCost.toStringAsFixed(1)}',
      child: GestureDetector(
        onTap: () => context.push('/cost-statistics'),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                AppColors.success.withValues(alpha: 0.1),
                AppColors.success.withValues(alpha: 0.05)
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppColors.success.withValues(alpha: 0.3),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('本周消费',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textSecondary)),
                    const SizedBox(height: 4),
                    Text('¥${weekCost.toStringAsFixed(1)}',
                        style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF2BAF74))),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('今日消费',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textSecondary)),
                    const SizedBox(height: 4),
                    Text('¥${todayCost.toStringAsFixed(1)}',
                        style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary)),
                  ],
                ),
              ),
              const Icon(LucideIcons.chevronRight,
                  color: AppColors.textTertiary, size: 20),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    _ttsService.dispose();
    super.dispose();
  }
}

/// 首页可折叠区块：默认收起只显示一行头部，点击展开/收起
class _FoldSection extends StatefulWidget {
  const _FoldSection({
    required this.icon,
    required this.color,
    required this.title,
    required this.child,
    this.subtitle,
    this.trailing,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;

  @override
  State<_FoldSection> createState() => _FoldSectionState();
}

class _FoldSectionState extends State<_FoldSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _expanded = !_expanded),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: widget.color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(widget.icon, color: widget.color, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (widget.subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.trailing != null) widget.trailing!,
              const SizedBox(width: 4),
              AnimatedRotation(
                turns: _expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 200),
                child: const Icon(LucideIcons.chevronDown,
                    size: 18, color: AppColors.textTertiary),
              ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          child: _expanded
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: widget.child,
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

class _CalorieGoalDialog extends StatefulWidget {
  final String initialValue;
  const _CalorieGoalDialog({required this.initialValue});

  @override
  State<_CalorieGoalDialog> createState() => _CalorieGoalDialogState();
}

class _CalorieGoalDialogState extends State<_CalorieGoalDialog> {
  late TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('设置每日卡路里目标', style: AppTextStyles.h5),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('请输入您的每日卡路里摄入目标',
              style: AppTextStyles.bodySmall
                  .copyWith(color: AppColors.textSecondary)),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: '卡路里目标',
              suffixText: 'kcal',
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              filled: true,
              fillColor: AppColors.backgroundSecondary,
            ),
            autofocus: true,
          ),
          const SizedBox(height: 8),
          Text('建议范围：1200-3000 kcal',
              style: AppTextStyles.bodySmall
                  .copyWith(color: AppColors.textTertiary)),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        ElevatedButton(
          onPressed: () {
            final value = double.tryParse(_controller.text);
            if (value != null && value >= 800 && value <= 5000) {
              Navigator.pop(context, value);
            } else {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('请输入有效的卡路里值 (800-5000)'),
                  backgroundColor: AppColors.error));
            }
          },
          style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: AppColors.textInverse),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 宏量营养素环形图绘制器
class _MacroDonutPainter extends CustomPainter {
  final double protein;
  final double carbs;
  final double fat;
  final double totalCalories;
  final Color proteinColor;
  final Color carbsColor;
  final Color fatColor;

  _MacroDonutPainter({
    required this.protein,
    required this.carbs,
    required this.fat,
    required this.totalCalories,
    required this.proteinColor,
    required this.carbsColor,
    required this.fatColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 按热量贡献加权：蛋白质 4cal/g，碳水 4cal/g，脂肪 9cal/g
    final proteinCal = protein * 4;
    final carbsCal = carbs * 4;
    final fatCal = fat * 9;
    final macroCal = proteinCal + carbsCal + fatCal;
    final otherCal = (totalCalories - macroCal).clamp(0, double.infinity);
    final total = macroCal + otherCal;
    if (total <= 0) return;

    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    final strokeWidth = radius * 0.3;

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    // 背景圆环
    final bgPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = AppColors.backgroundTertiary;
    canvas.drawCircle(center, radius - strokeWidth / 2, bgPaint);

    // 绘制各段（含"其他"灰色段）
    double startAngle = -3.14159265 / 2; // 从顶部开始
    final segments = [
      (proteinCal, proteinColor),
      (carbsCal, carbsColor),
      (fatCal, fatColor),
      if (otherCal > 0) (otherCal, AppColors.textTertiary),
    ];

    for (final (value, color) in segments) {
      if (value <= 0) continue;
      final sweepAngle = (value / total) * 2 * 3.14159265;
      paint.color = color;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius - strokeWidth / 2),
        startAngle,
        sweepAngle,
        false,
        paint,
      );
      startAngle += sweepAngle;
    }
  }

  @override
  bool shouldRepaint(covariant _MacroDonutPainter oldDelegate) {
    return oldDelegate.protein != protein ||
        oldDelegate.carbs != carbs ||
        oldDelegate.fat != fat ||
        oldDelegate.totalCalories != totalCalories;
  }
}

class _FoodNameDialog extends StatefulWidget {
  final String initialValue;
  const _FoodNameDialog({required this.initialValue});

  @override
  State<_FoodNameDialog> createState() => _FoodNameDialogState();
}

class _FoodNameDialogState extends State<_FoodNameDialog> {
  late TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑食物名称', style: AppTextStyles.h5),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _controller,
            decoration: const InputDecoration(
                labelText: '食物名称', border: OutlineInputBorder()),
            autofocus: true,
            maxLength: 100,
          ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        ElevatedButton(
          onPressed: () {
            final name = _controller.text.trim();
            if (name.isNotEmpty) Navigator.pop(context, name);
          },
          style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: AppColors.textInverse),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
