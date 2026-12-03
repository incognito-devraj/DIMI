import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

const dimiPageTitleStyle = TextStyle(
  fontFamily: 'Poppins',
  fontSize: 26,
  fontWeight: FontWeight.w600,
  color: AppColors.textPrimary,
);

/// Compact main-page title row aligned to the To-Dos header baseline.
class DimiPageHeader extends StatelessWidget {
  const DimiPageHeader({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 32,
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: dimiPageTitleStyle,
          ),
        ),
        if (trailing != null) trailing!,
      ],
    ),
  );
}
