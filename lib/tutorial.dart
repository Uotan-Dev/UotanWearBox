import 'platform_support.dart';
import 'app_theme.dart';
import 'miuix_titled_page.dart';
import 'package:flutter/material.dart';
import 'l10n/l10n.dart';

const String _tutorialImage = 'assets/adb.png';

/// 教程图片的像素尺寸
const Size _tutorialImageSize = Size(2578, 1512);

/// 教程图片中 8 张手表截图（4 列 × 2 行）各自的像素区域，按步骤顺序排列
const List<Rect> _tutorialSteps = [
  Rect.fromLTWH(220, 33, 487, 486),
  Rect.fromLTWH(772, 33, 487, 486),
  Rect.fromLTWH(1323, 33, 487, 486),
  Rect.fromLTWH(1871, 33, 487, 486),
  Rect.fromLTWH(220, 749, 487, 486),
  Rect.fromLTWH(772, 749, 487, 486),
  Rect.fromLTWH(1323, 749, 487, 486),
  Rect.fromLTWH(1871, 749, 487, 486),
];

class TutorialPage extends StatelessWidget {
  const TutorialPage({super.key});

  @override
  Widget build(BuildContext context) {
    // 窄屏：整张图缩到屏幕宽度后截图过小，拆成单张截图按两列排列
    if (isNarrowLayout(context)) {
      return MiuixTitledPage(
        title: context.l10n.tutorialTitle,
        showBackButton: true,
        body: GridView.count(
          crossAxisCount: 2,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio:
              _tutorialSteps.first.width / _tutorialSteps.first.height,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
          children: [
            for (final Rect step in _tutorialSteps) _TutorialStep(source: step),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(90.0),
        child: Padding(
          padding: const EdgeInsets.only(top: 40),
          child: GestureDetector(
            onPanStart: (details) => startWindowDrag(),
            child: Container(
              color: Colors.transparent,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      IconButton(
                        icon: Icon(Icons.arrow_back,
                            color: context.palette.text, size: 20),
                        onPressed: () {
                          Navigator.pop(context);
                        },
                      ),
                      const SizedBox(width: 5),
                      Text(
                        context.l10n.tutorialTitle,
                        style: TextStyle(
                          color: context.palette.text,
                          fontSize: 26,
                          fontFamily: 'MiSansLight',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: Center(
        child: Padding(
          padding:
              const EdgeInsets.only(left: 30, right: 30, bottom: 30, top: 10),
          child: Image.asset(
            _tutorialImage,
            fit: BoxFit.contain,
          ),
        ),
      ),
    );
  }
}

/// 从教程图片中裁出一张手表截图，按可用宽度缩放显示
class _TutorialStep extends StatelessWidget {
  const _TutorialStep({required this.source});

  final Rect source;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double scale = constraints.maxWidth / source.width;
        return ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: OverflowBox(
            alignment: Alignment.topLeft,
            maxWidth: double.infinity,
            maxHeight: double.infinity,
            child: Transform.translate(
              offset: Offset(-source.left * scale, -source.top * scale),
              child: Image.asset(
                _tutorialImage,
                width: _tutorialImageSize.width * scale,
                height: _tutorialImageSize.height * scale,
                fit: BoxFit.fill,
              ),
            ),
          ),
        );
      },
    );
  }
}
