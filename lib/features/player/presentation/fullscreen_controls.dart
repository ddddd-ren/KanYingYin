import 'package:flutter/animation.dart';

/// 只驱动已有的控制栏滑入动画，窗口和视频画面不参与。
void revealFullscreenControls(
  AnimationController controller, {
  required bool animate,
}) {
  if (!animate) {
    controller.value = controller.upperBound;
    return;
  }
  // 已展开时仅重放末段。连续切换时从当前进度继续，避免控制栏跳回屏外。
  controller.forward(from: controller.isCompleted ? 0.7 : null);
}
