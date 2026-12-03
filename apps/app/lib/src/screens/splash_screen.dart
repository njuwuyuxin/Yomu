import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu/src/widgets/brand_mark.dart';
import 'package:material_ui/material_ui.dart';

/// 冷启动读取钥匙串期间的过渡页。
///
/// 只做一件事：不要让用户看到空白，也不要闪现"未登录"再跳走。
///
/// 品牌标（112dp）严格居中，与原生启动屏同尺寸同位置；转圈用 Stack 叠在下方，
/// 不参与布局，避免整组居中把标顶高、从原生窗口切进来时跳一下。
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: GlassPageBackground(
        child: Center(
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              BrandMark(size: AppSizes.brandMarkLg),
              Positioned(
                top: AppSizes.brandMarkLg + AppSpacing.xl,
                left: 0,
                right: 0,
                child: Center(
                  child: SizedBox(
                    width: AppSizes.iconLg,
                    height: AppSizes.iconLg,
                    child: CircularProgressIndicator(
                      strokeWidth: AppSizes.spinnerStroke,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
