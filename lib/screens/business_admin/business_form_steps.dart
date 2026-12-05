part of 'business_form_screen.dart';

// 단계 표시·이동 버튼 · 1단계(업종) · 2단계(기본 정보·대표 이미지) · 주소 검색·좌표 확인.
extension _BusinessFormSteps on _BusinessFormScreenState {
  Widget _buildStepIndicator(BuildContext context, ThemeData theme) {
    const stepLabels = ['업종 선택', '기본 정보', '상세 정보'];
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 20),
        vertical: ResponsiveHelper.spacing(context, 14),
      ),
      child: Row(
        children: List.generate(stepLabels.length * 2 - 1, (i) {
          if (i.isOdd) {
            final isCompleted = i ~/ 2 < _currentStep;
            return Expanded(
              // 연결선은 남는 폭만 가져간다 — 라벨이 먼저 자리를 받는다.
              flex: 1,
              child: Container(
                height: 2,
                color: isCompleted ? theme.primaryColor : AppColors.grey200,
              ),
            );
          }
          final stepIndex = i ~/ 2;
          final isCompleted = stepIndex < _currentStep;
          final isCurrent = stepIndex == _currentStep;
          // 숫자 원 지름 — 숫자(13 굵게)의 한 줄 높이 + 6, 최소 28(배율 1.0 은 그대로).
          //   배율 2.0 에서 28 고정 원 밖으로 흰 숫자가 나가 바탕에 묻혔다('3' 위아래 잘림).
          const digitStyle = TextStyle(fontWeight: FontWeight.bold, fontSize: 13);
          final digitPainter = TextPainter(
            text: TextSpan(text: '${stepIndex + 1}', style: DefaultTextStyle.of(context).style.merge(digitStyle)),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            // B 원 32(높이 26 = 13 × 2.0) · 실제 숫자 줄 37. r3 가설: 측정 context 가 Material 밖이었다(호출부 Builder) — locale 은 숫자 Text 와 같게 둔다.
            locale: Localizations.maybeLocaleOf(context),
          )..layout();
          final circle = digitPainter.height + 6 > 28 ? digitPainter.height + 6 : 28.0;
          digitPainter.dispose();
          // [R7-PREDEVICE-STABILIZATION.1] 단계 칸이 맨 `Column` 이었다.
          //
          //   Row 는 자식에게 무한 폭을 주므로 라벨('업종 선택' 등)이
          //   줄바꿈하지 못했고, 배율 2.0 에서 세 칸 합이 가용폭을 넘겨
          //   320dp 에서 오른쪽 78px · 360dp 에서 40px 넘쳤다.
          //   칸을 `Expanded` 로 만들면 라벨은 **줄바꿈**하고 표시기는
          //   세로로 늘어난다 — 어느 단계인지 잘리지 않는다.
          return Expanded(
            flex: 3,
            child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: circle,
                height: circle,
                decoration: BoxDecoration(
                  color: isCompleted || isCurrent
                      ? theme.primaryColor
                      : AppColors.grey200,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? const Icon(Icons.check, size: 14, color: AppColors.textOnDark)
                      : Text(
                          '${stepIndex + 1}',
                          // 다음 단계 숫자 grey500 이 grey200 원 위 2.31:1(PNG) — 읽기용 보조색(5.10:1).
                          style: TextStyle(
                            color: isCurrent ? AppColors.textOnDark : AppColors.textSecondary,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                ),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 4)),
              // 320·2.0 에서 '업종 선 / 택' 으로 끊겼다 — 낱말 단위('업종 / 선택'), 원문은 낭독용
              Text(
                TextLayout.keepWords(stepLabels[stepIndex]),
                semanticsLabel: stepLabels[stepIndex],
                textAlign: TextAlign.center,
                // 현재가 아닌 단계 라벨 grey500 이 화면 바탕 F6F7FA 위 2.50:1(PNG) — 읽어야 하는 단계 이름이라
                //   textSecondary(5.52:1). 현재 단계의 브랜드색·굵기 강조는 그대로.
                style: ResponsiveHelper.tinyStyle(context).copyWith(
                  color: isCurrent ? theme.primaryColor : AppColors.textSecondary,
                  fontWeight:
                      isCurrent ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ],
            ),
          );
        }),
      ),
    );
  }

  Widget _buildNavigationButtons(BuildContext context) {
    final isLastStep = _currentStep == 2;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        0,
        ResponsiveHelper.spacing(context, 16),
        0,
        ResponsiveHelper.spacing(context, 8),
      ),
      child: Row(
        children: [
          if (_currentStep > 0) ...[
            Expanded(
              child: CommonWidgets.outlineButton(
                context: context,
                text: '이전',
                icon: Icons.arrow_back,
                onPressed: _onStepCancel,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
          ],
          Expanded(
            child: CommonWidgets.primaryButton(
              context: context,
              text: isLastStep ? '저장하기' : '다음',
              icon: isLastStep ? Icons.check : Icons.arrow_forward,
              onPressed: _onStepContinue,
              isLoading: _isLoading,
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 📍 Step 1: 업종 선택
  // ============================================================

  Widget _buildCategoryStep(BuildContext context, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 공용 infoCard 는 글자를 카드색 90% 로 그려 브랜드색일 때 옅은 면 위 3.87:1(PNG) — 작은 글자 4.5 미달.
        //   공용 위젯(소비처 4곳)은 그대로 두고 이 소비처만 brandDark 를 넘긴다(브랜드 100% 도 4.53 로 경계값이라 여유를 둔다).
        CommonWidgets.infoCard(
          context: context,
          message: '사업장의 업종을 선택해주세요',
          icon: Icons.category,
          color: AppColors.brandDark,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 16)),

        // 업종 카테고리
        ...AppConstants.jobCategories.entries.map((entry) {
          return Container(
            margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _selectedCategory == entry.key
                    ? theme.primaryColor
                    : AppColors.grey300,
                width: _selectedCategory == entry.key ? 2 : 1,
              ),
            ),
            child: ExpansionTile(
              title: Row(
                children: [
                  Icon(
                    _getCategoryIcon(entry.key),
                    color: _selectedCategory == entry.key
                        ? theme.primaryColor
                        : AppColors.grey600,
                    size: ResponsiveHelper.iconSize(context, 24),
                  ),
                  SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                  Text(
                    entry.key,
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                      color: _selectedCategory == entry.key
                          ? theme.primaryColor
                          : AppColors.grey800,
                    ),
                  ),
                ],
              ),
              children: [
              RadioGroup<String>(
                groupValue: _selectedSubCategory,
                onChanged: (value) {
                  setState(() {
                    _selectedCategory = entry.key;
                    _selectedSubCategory = value;
                  });
                },
                child: Column(
                  children: entry.value.map((subCategory) {
                    final isSelected = _selectedSubCategory == subCategory;
                    return Container(
                      margin: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 8),
                        vertical: ResponsiveHelper.spacing(context, 4),
                      ),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? theme.primaryColor.withValues(alpha: 0.1)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: RadioListTile<String>(
                        title: Text(
                          subCategory,
                          style: ResponsiveHelper.bodyStyle(context).copyWith(
                            color: isSelected ? theme.primaryColor : AppColors.grey800,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          ),
                        ),
                        value: subCategory,
                        activeColor: theme.primaryColor,
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
            ),
          );
        }),

        SizedBox(height: ResponsiveHelper.spacing(context, 16)),
      ],
    );
  }

  IconData _getCategoryIcon(String category) {
    switch (category) {
      case '회사':
        return Icons.business;
      case '매장':
        return Icons.store;
      case '기타':
        return Icons.more_horiz;
      default:
        return Icons.category;
    }
  }

  // ============================================================
  // 📍 Step 2: 기본 정보
  // ============================================================

  Widget _buildBasicInfoStep(BuildContext context, ThemeData theme) {
    return Form(
        key: _formKey,
        autovalidateMode: _autoValidate 
            ? AutovalidateMode.onUserInteraction 
            : AutovalidateMode.disabled,
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 대표 이미지
          CommonWidgets.sectionHeader(
            context: context,
            title: '대표 이미지',
            icon: Icons.image_outlined,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _buildMainImagePicker(context, theme),

          SizedBox(height: ResponsiveHelper.spacing(context, 24)),

          // 사업장명
          CommonWidgets.sectionHeader(
            context: context,
            title: '사업장 정보',
            icon: Icons.business_outlined,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),

          CommonWidgets.textField(
            context: context,
            controller: _nameController,
            label: '사업장명 (정식 명칭)',
            hint: '예: OOO사업장',
            icon: Icons.business,
            // D01: 빈 문자열(공백 포함) 저장 방어 — trim() 후 검사
            validator: (value) {
              if (value == null || value.trim().isEmpty) return '사업장명을 입력하세요';
              if (value.trim().length > 100) return '사업장명은 100자 이하로 입력해주세요';
              return null;
            },
          ),

          SizedBox(height: ResponsiveHelper.spacing(context, 16)),

          // 사업자번호
          TextFormField(
            controller: _businessNumberController,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9-]')),
              LengthLimitingTextInputFormatter(12),
            ],
            style: ResponsiveHelper.bodyStyle(context),
            decoration: InputDecoration(
              labelText: '사업자등록번호',
              hintText: '000-00-00000',
              prefixIcon: Icon(Icons.badge, color: theme.primaryColor),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: AppColors.grey300),
              ),
            ),
            onChanged: (value) {
              final formatted = FormatHelper.formatBusinessNumber(value);
              if (formatted != value) {
                _businessNumberController.value = TextEditingValue(
                  text: formatted,
                  selection: TextSelection.collapsed(offset: formatted.length),
                );
              }
            },
            validator: (value) {
              if (value == null || value.isEmpty) return '사업자번호를 입력하세요';
              final cleaned = value.replaceAll('-', '');
              if (cleaned.length != 10) return '10자리를 입력하세요';
              return null;
            },
          ),
          
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          CommonWidgets.textField(
            context: context,
            controller: _companyNameController,
            label: '상호명 (법적 회사명)',
            hint: '예: (주)홍길동물류',
            icon: Icons.store,
            // D01: 공백만 입력 시 저장 방어
            validator: (value) {
              if (value == null || value.trim().isEmpty) return '상호명을 입력하세요';
              if (value.trim().length > 100) return '상호명은 100자 이하로 입력해주세요';
              return null;
            },
          ),

          SizedBox(height: ResponsiveHelper.spacing(context, 16)),

          // 대표자 성명
          CommonWidgets.textField(
            context: context,
            controller: _ownerNameController,
            label: '대표자 성명',
            hint: '예: 홍길동',
            icon: Icons.person_outline,
          ),

          SizedBox(height: ResponsiveHelper.spacing(context, 16)),

          // 주소
          CommonWidgets.textField(
            context: context,
            controller: _addressController,
            label: '주소',
            hint: '주소 검색 또는 직접 입력',
            icon: Icons.location_on,
            readOnly: false,
            onTap: () => _searchAddress(),
            validator: (value) {
              if (value == null || value.isEmpty) return '주소를 입력하세요';
              return null;
            },
          ),

          // 사업장 위치 상태 — 원인마다 다른 말을 한다.
          //   'GPS' 라고 부르지 않는다. 이 값은 주소로 찾은 **사업장 위치**
          //   이지 관리자 기기의 현재 위치가 아니다.
          if (_addressController.text.isNotEmpty) _buildLocationChip(context),

          SizedBox(height: ResponsiveHelper.spacing(context, 16)),

          // 상세주소
          CommonWidgets.textField(
            context: context,
            controller: _detailAddressController,
            label: '상세주소',
            hint: '동/호수 등',
            icon: Icons.home,
          ),

          SizedBox(height: ResponsiveHelper.spacing(context, 16)),

          // 전화번호
          CommonWidgets.textField(
            context: context,
            controller: _phoneController,
            label: '연락처',
            hint: '02-1234-5678',
            icon: Icons.phone,
            keyboardType: TextInputType.phone,
            validator: (v) {
              if (v != null && v.isNotEmpty &&
                  !RegExp(r'^[\d\-\+\(\)\s]+$').hasMatch(v)) {
                return '숫자, 하이픈(-), 공백만 입력 가능합니다';
              }
              return null;
            },
          ),

          SizedBox(height: ResponsiveHelper.spacing(context, 16)),

          // 사업자등록증 (신규 등록 필수 / 수정 시 선택)
          // 큰 글자에서 제목이 낱말 안 음절 사이로 끊기지 않게 — 낱말 사이에서만 줄을 바꾼다(표시만 · 읽기 도구는 원문 · 공용 제목 일괄 변경 0).
          Semantics(
            label: _licenseSectionTitle,
            excludeSemantics: true,
            child: CommonWidgets.sectionHeader(
              context: context,
              title: TextLayout.keepWords(_licenseSectionTitle),
              icon: Icons.description_outlined,
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          if (!_isEditMode)
            Padding(
              padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
              // warning(화면 바탕 위 약 2.0) → warningDark(약 4.9 · DU1 기준 warning 글자). 등록증 칸 테두리(warning)는 그대로다.
              // 큰 글자에서 '사업자등 / 록증'처럼 음절 사이에서 끊겼다 — 낱말 사이에서만 줄을 바꾼다. 읽기 도구에는 원문.
              child: Text(
                TextLayout.keepWords('신규 사업장 등록 시 사업자등록증 이미지가 필요합니다.'),
                semanticsLabel: '신규 사업장 등록 시 사업자등록증 이미지가 필요합니다.',
                style: ResponsiveHelper.tinyStyle(context, color: AppColors.warningDark),
              ),
            ),
          _buildBusinessLicensePicker(context, theme),

          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
        ],
      ),
    );
  }

  /// [DU587b] 사업자등록증 섹션 제목 원문 — 신규 등록 '(필수)' · 승인된 사업장 수정 '(잠금)' · 그 밖 수정 '(선택)'(분기 그대로).
  ///   화면 글(낱말 묶음)과 읽기 도구(원문)가 같은 글을 쓴다.
  String get _licenseSectionTitle =>
      '사업자등록증${_isEditMode ? (widget.business?.isApproved == true ? ' (잠금)' : ' (선택)') : ' (필수)'}';

  /// 대표 이미지 선택
  Widget _buildMainImagePicker(BuildContext context, ThemeData theme) {
    final hasImage = _mainImage != null || _mainImageUrl != null;
    
    return Stack(
      children: [
        GestureDetector(
          onTap: () => _pickMainImage(),
          child: Container(
            width: double.infinity,
            height: 180,
            decoration: BoxDecoration(
              color: AppColors.grey200,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.grey300),
              image: _mainImage != null
                  ? DecorationImage(
                      image: kIsWeb
                          ? NetworkImage(_mainImage!.path) as ImageProvider
                          : FileImage(_mainImage!),
                      fit: BoxFit.cover,
                    )
                  : _mainImageUrl != null
                      ? DecorationImage(
                          image: CachedNetworkImageProvider(_mainImageUrl!),
                          fit: BoxFit.cover,
                        )
                      : null,
            ),
            child: !hasImage
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.add_photo_alternate,
                        size: ResponsiveHelper.iconSize(context, 48),
                        color: AppColors.grey400,
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                      // grey600(grey200 면 위 3.97) → textSecondary(5.10 · 3단계 '사진 추가'와 같다 · DU473).
                      Text(
                        '대표 이미지 추가 (선택)',
                        style: ResponsiveHelper.bodyStyle(context).copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  )
                : null,
          ),
        ),
        // 삭제 버튼 (이미지가 있을 때만 표시)
        if (hasImage)
          Positioned(
            top: ResponsiveHelper.spacing(context, 8),
            right: ResponsiveHelper.spacing(context, 8),
            child: GestureDetector(
              onTap: () {
                // TMP-01: 선택 취소된 임시 압축 파일 즉시 정리 (fire-and-forget)
                _mainImage?.delete().ignore();
                setState(() {
                  _mainImage = null;
                  // 기존 URL 삭제 목록에 추가
                  if (_mainImageUrl != null) {
                    _imagesToDelete.add(_mainImageUrl!);
                  }
                  _mainImageUrl = null;
                });
              },
              child: Container(
                padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
                decoration: BoxDecoration(
                  color: AppColors.scrim60,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.close,
                  color: AppColors.textOnDark,
                  size: ResponsiveHelper.iconSize(context, 20),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _pickMainImage() async {
    final image = await ImageHelper.pickAndCompressImage(
      context,
      type: ImageType.general,
      useBottomSheet: true,
    );

    if (!mounted || image == null) return;
    final prev = _mainImage;
    setState(() => _mainImage = image);
    prev?.delete().ignore(); // [WAGE-L2] 교체 전 임시 파일 삭제
  }

  Future<void> _pickAdditionalImages() async {
    final totalImages = _additionalImages.length + _additionalImageUrls.length;

    if (totalImages >= 5) {
      ToastHelper.showError('최대 5장까지 추가할 수 있습니다');
      return;
    }

    final images = await ImageHelper.pickAndCompressMultipleImages(
      context,
      maxImages: 5,
      currentCount: totalImages,
      type: ImageType.general,
    );

    if (!mounted || images.isEmpty) return;
    setState(() => _additionalImages.addAll(images));
  }

  Future<void> _searchAddress() async {
    try {
      final result = await DaumAddressService.searchAddress(context);

      if (result != null && mounted) {
        setState(() {
          _addressController.text = result.fullAddress;
          _city = result.sigungu?.isNotEmpty == true
              ? result.sigungu
              : FormatHelper.parseAddressCity(result.fullAddress);
          _district = result.bname?.isNotEmpty == true
              ? result.bname
              : FormatHelper.parseAddressDistrict(result.fullAddress);
        });
        // 좌표는 여기서부터 이 화면이 책임진다.
        await _resolveCoordinates(result.fullAddress);
      }
    } catch (e) {
      debugPrint('⚠️ 주소 검색 실패, 수기 입력 모드: $e');
      if (mounted) _showManualAddressDialog();
    }
  }

  Future<void> _resolveCoordinates(String address) async {
    final requestId = ++_geocodeRequestId;
    setState(() {
      _isResolvingLocation = true;
      _locationFailure = null;
      // 조회 중에는 이전 주소의 좌표를 들고 있지 않는다 — 그 사이에 저장하면
      // 주소와 좌표가 서로 다른 곳을 가리킨다.
      _latitude = null;
      _longitude = null;
      _resolvedAddress = null;
    });

    final result = await GeocodingService.resolveAddress(address);

    // 내가 마지막 요청이 아니면 아무것도 쓰지 않는다. 사용자가 A 를 고른 뒤
    // 곧바로 B 를 골랐다면 화면의 주소는 B 인데 이 결과는 A 의 것이다.
    if (!mounted || requestId != _geocodeRequestId) return;

    setState(() {
      _isResolvingLocation = false;
      if (result.isResolved) {
        _latitude = result.latitude;
        _longitude = result.longitude;
        _resolvedAddress = address;
        _locationFailure = null;
      } else {
        _locationFailure = result.status;
      }
    });
  }

  /// 상태 칩에 쓸 문구. 원인마다 다음 행동이 다르므로 문장도 다르다.
  /// 문구·행동은 `business_location_status.dart` 가 정한다(그쪽이 테스트
  /// 대상이다). 여기서는 그 결과에 아이콘·색만 붙인다.
  ({String text, IconData icon, Color color, LocationAction action})
      _locationChip() {
    final copy = businessLocationCopy(
      resolving: _isResolvingLocation,
      resolved: _hasUsableLocation,
      failure: _locationFailure,
    );

    final (IconData icon, Color color) = switch (copy.action) {
      _ when _isResolvingLocation =>
        (Icons.location_searching, AppColors.textSecondary),
      _ when _hasUsableLocation => (Icons.place, AppColors.success),
      LocationAction.retry => (Icons.cloud_off_outlined, AppColors.warning),
      LocationAction.manual when _locationFailure == GeocodeStatus.notFound =>
        (Icons.wrong_location_outlined, AppColors.warning),
      LocationAction.manual => (Icons.error_outline, AppColors.error),
      LocationAction.none =>
        (Icons.location_on_outlined, AppColors.textSecondary),
    };

    return (text: copy.text, icon: icon, color: color, action: copy.action);
  }

  /// 위치 상태 글자 — 의미색 글자는 진한 짝(글자 = 진한 짝 · DU425–427 · DU1 기준). 중립(textSecondary)은 그대로.
  ///   아이콘 · 진행 표시 · 다시 시도 아이콘은 chip.color(기본색) 그대로다.
  Color _locationInk(Color c) => c == AppColors.success
      ? AppColors.successDark
      : c == AppColors.warning
          ? AppColors.warningDark
          : c == AppColors.error
              ? AppColors.errorDark
              : c;

  Widget _buildLocationChip(BuildContext context) {
    final chip = _locationChip();
    final address = _addressController.text.trim();
    // 재시도는 "같은 주소로 다시 조회" 다 — 주소 검색창을 다시 열지 않는다.
    final onTap = switch (chip.action) {
      LocationAction.retry when address.isNotEmpty =>
        () => _resolveCoordinates(address),
      LocationAction.manual => _showManualAddressDialog,
      _ => null,
    };

    return Padding(
      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 6)),
      child: GestureDetector(
        onTap: onTap,
        child: Row(
          children: [
            if (_isResolvingLocation)
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  valueColor: AlwaysStoppedAnimation(chip.color),
                ),
              )
            else
              Icon(chip.icon, size: 14, color: chip.color),
            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
            // [CLAUDE.md 모바일 UI] 문장이 길어졌다 — 좁은 화면에서 넘치지
            //   않게 남은 폭 안에서 줄바꿈시킨다.
            Expanded(
              child: Text(
                chip.text,
                style: ResponsiveHelper.tinyStyle(context, color: _locationInk(chip.color)),
              ),
            ),
            if (onTap != null) ...[
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              Icon(Icons.refresh, size: 12, color: chip.color),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _showManualAddressDialog() async {
    // _ManualAddressDialog(StatefulWidget)이 controller 3개를
    // 직접 소유하고 State.dispose()에서 해제한다.
    final result = await showDialog<_ManualAddressResult>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const _ManualAddressDialog(),
    );
    if (mounted && result != null && result.address.isNotEmpty) {
      setState(() => _addressController.text = result.address);
      // 수기 입력에서 좌표를 직접 적었으면 그것을 쓴다 —
      //   지도 검색이 못 찾는 주소를 위한 탈출구다. 적지 않았으면 여기서도
      //   주소로 좌표를 찾는다. 예전에는 좌표 칸을 비워 두면 그대로 좌표
      //   없는 사업장이 만들어졌다.
      if (result.lat != null && result.lng != null) {
        setState(() {
          _geocodeRequestId++; // 진행 중이던 조회 결과를 무효화한다
          _isResolvingLocation = false;
          _locationFailure = null;
          _latitude = result.lat;
          _longitude = result.lng;
          _resolvedAddress = result.address;
        });
      } else {
        await _resolveCoordinates(result.address);
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// FC-BIZ-01 OWNERSHIP FIX: _ManualAddressDialog
// controller 3개를 Dialog State가 직접 소유하고 dispose().
// ─────────────────────────────────────────────────────────────────────────────

class _ManualAddressResult {
  final String address;
  final double? lat;
  final double? lng;
  const _ManualAddressResult({required this.address, this.lat, this.lng});
}

class _ManualAddressDialog extends StatefulWidget {
  const _ManualAddressDialog();

  @override
  State<_ManualAddressDialog> createState() => _ManualAddressDialogState();
}

class _ManualAddressDialogState extends State<_ManualAddressDialog> {
  final _addressCtrl = TextEditingController();
  final _latCtrl = TextEditingController(text: '37.5665');
  final _lngCtrl = TextEditingController(text: '126.9780');

  @override
  void dispose() {
    _addressCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StyledDialog(
      title: '주소 직접 입력',
      icon: Icons.location_on,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _addressCtrl,
              decoration: const InputDecoration(
                labelText: '주소',
                hintText: '서울시 강남구 테헤란로 123',
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _latCtrl,
                    decoration: const InputDecoration(labelText: '위도'),
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _lngCtrl,
                    decoration: const InputDecoration(labelText: '경도'),
                    keyboardType: TextInputType.number,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        StyledDialogButton.cancel(
          onPressed: () => Navigator.pop(context),
        ),
        StyledDialogButton.primary(
          text: '확인',
          onPressed: () => Navigator.pop(
            context,
            _ManualAddressResult(
              address: _addressCtrl.text,
              lat: double.tryParse(_latCtrl.text),
              lng: double.tryParse(_lngCtrl.text),
            ),
          ),
        ),
      ],
    );
  }
}
