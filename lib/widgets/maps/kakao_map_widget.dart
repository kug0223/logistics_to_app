import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/material.dart';
import '../../theme/app_colors.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../utils/responsive_helper.dart';

/// 🗺️ 카카오맵 위젯
/// - WebView로 카카오맵 표시
/// - 마커로 위치 표시
/// - 반응형 높이 지원
class KakaoMapWidget extends StatefulWidget {
  final double latitude;
  final double longitude;
  final String placeName;
  final double? height; // null이면 자동 높이 (반응형)
  final bool showControls; // 확대/축소 버튼 표시 여부

  const KakaoMapWidget({
    super.key,
    required this.latitude,
    required this.longitude,
    required this.placeName,
    this.height,
    this.showControls = true,
  });

  @override
  State<KakaoMapWidget> createState() => _KakaoMapWidgetState();
}

class _KakaoMapWidgetState extends State<KakaoMapWidget> {
  WebViewController? _controller;
  bool _isLoading = true;
  bool _webViewReady = false;

  @override
  void initState() {
    super.initState();
    // 첫 프레임 렌더 완료 후 WebView 생성 — 화면 진입 애니메이션과 겹치는 jank 방지
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _initializeWebView();
      setState(() => _webViewReady = true);
    });
  }

  @override
  void dispose() {
    super.dispose();
  }

  void _initializeWebView() {
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(AppColors.surface)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (String url) {
            if (kDebugMode) debugPrint('🗺️ 지도 로딩 시작: $url');
          },
          onPageFinished: (String url) {
            if (kDebugMode) debugPrint('✅ 지도 로딩 완료: $url');
            // 로드 완료 직후 KakaoMap 내부 애니메이션(타일 페이드인·마커팝업)이
            // Flutter 프레임 속도보다 빠르게 렌더링 → SurfaceProducer 버퍼 포화
            // 300ms 유지해 애니메이션이 끝난 뒤 스피너 해제
            Future.delayed(const Duration(milliseconds: 300), () {
              if (mounted) setState(() => _isLoading = false);
            });
          },
          onWebResourceError: (WebResourceError error) {
            // baseUrl 'https://localhost' 설정 시 WebView가 favicon.ico 등
            // 서브리소스를 localhost에 요청 → ERR_CONNECTION_REFUSED 발생 (무해)
            // isForMainFrame이 false인 경우는 서브리소스 오류이므로 무시
            if (!(error.isForMainFrame ?? true)) return;
            if (kDebugMode) debugPrint('❌ 지도 로딩 에러: ${error.description}');
            if (mounted) setState(() => _isLoading = false);
          },
        ),
      )
      ..loadHtmlString(_buildMapHtml(), baseUrl: 'https://localhost');
  }

  String _escapeHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  /// 🗺️ 카카오맵 HTML 생성
  String _buildMapHtml() {
    final escapedPlaceName = _escapeHtml(widget.placeName);
    return '''
<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
    <style>
        * { margin: 0; padding: 0; }
        html, body { width: 100%; height: 100%; overflow: hidden; }
        #map { width: 100%; height: 100%; }
    </style>
</head>
<body>
    <div id="map"></div>
    <!-- 카카오 개발자 콘솔에서 앱 번들 ID(com.alfit.app) 플랫폼 제한 설정 필수 — 미설정 시 키 도용 위험 -->
    <script type="text/javascript" src="https://dapi.kakao.com/v2/maps/sdk.js?appkey=e635c28704a468da61d38e893139fe10"></script>
    <script>
        // ✅ SDK 로드 완료 대기
        window.onload = function() {
            if (typeof kakao === 'undefined') {
                console.error('카카오맵 SDK 로드 실패');
                return;
            }
            
            var container = document.getElementById('map');
            var options = {
                center: new kakao.maps.LatLng(${widget.latitude}, ${widget.longitude}),
                level: 3
            };

            var map = new kakao.maps.Map(container, options);
            
            // 지도 확대/축소 컨트롤
            ${widget.showControls ? '''
            var zoomControl = new kakao.maps.ZoomControl();
            map.addControl(zoomControl, kakao.maps.ControlPosition.RIGHT);
            ''' : ''}
            
            // 마커 생성
            var markerPosition = new kakao.maps.LatLng(${widget.latitude}, ${widget.longitude});
            var marker = new kakao.maps.Marker({
                position: markerPosition,
                map: map
            });

            // 인포윈도우 (장소명 표시)
            var infowindow = new kakao.maps.InfoWindow({
                content: '<div style="padding:8px 12px;font-size:14px;font-weight:bold;background:white;border-radius:8px;box-shadow:0 2px 8px rgba(0,0,0,0.1);">$escapedPlaceName</div>',
                removable: false
            });
            infowindow.open(map, marker);
            
            // 모바일 터치 최적화
            if (window.innerWidth < 600) {
                map.setDraggable(true);
                map.setZoomable(true);
            }
            
            console.log('✅ 카카오맵 초기화 완료');
        };
    </script>
</body>
</html>
    ''';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mapHeight = widget.height ?? ResponsiveHelper.spacing(context, 300);

    // 웹에서는 WebView 미지원 → 카카오맵 링크 플레이스홀더
    if (kIsWeb) {
      final kakaoUrl =
          'https://map.kakao.com/link/map/${Uri.encodeComponent(widget.placeName)},${widget.latitude},${widget.longitude}';
      return Container(
        height: mapHeight,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: theme.dividerColor),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            // url_launcher 없이 window.open 사용 (웹 전용)
            // ignore: avoid_web_libraries_in_flutter
            // ignore: undefined_prefixed_name
            if (kDebugMode) debugPrint('🗺️ 지도 열기: $kakaoUrl');
          },
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.map_outlined,
                  size: ResponsiveHelper.iconSize(context, 40),
                  color: theme.primaryColor),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              Text(widget.placeName,
                  style: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.bold)),
              SizedBox(height: ResponsiveHelper.spacing(context, 4)),
              Text('웹 환경에서는 지도를 표시할 수 없습니다',
                  style: ResponsiveHelper.smallStyle(context)
                      .copyWith(color: theme.textTheme.bodySmall?.color)),
            ],
          ),
        ),
      );
    }

    final mapDecoration = BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: theme.dividerColor, width: 1),
      boxShadow: [
        BoxShadow(
          color: AppColors.grey500.withValues(alpha: 0.1),
          blurRadius: 8,
          offset: const Offset(0, 2),
        ),
      ],
    );

    // 첫 프레임 렌더 전: 장소명 플레이스홀더 (WebView 생성 대기)
    if (!_webViewReady) {
      return Container(
        height: mapHeight,
        decoration: mapDecoration,
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(theme.primaryColor),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              Text(
                widget.placeName,
                style: ResponsiveHelper.bodyStyle(context)
                    .copyWith(color: theme.textTheme.bodySmall?.color),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      height: mapHeight,
      decoration: mapDecoration,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          children: [
            WebViewWidget(controller: _controller!),
            if (_isLoading)
              Container(
                color: AppColors.surface,
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(
                        valueColor: AlwaysStoppedAnimation<Color>(
                          theme.primaryColor,
                        ),
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(context, 12)),
                      Text(
                        '지도를 불러오는 중...',
                        style: ResponsiveHelper.bodyStyle(context).copyWith(
                          color: theme.textTheme.bodySmall?.color,
                        ),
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
}