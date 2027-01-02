import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/core/app_version.dart';
import 'package:kanyingyin/pages/about/about_page.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/pages/logs/logs_page.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/utils/version_history.dart';

class AboutModule extends Module {
  @override
  void binds(i) {}

  @override
  void routes(r) {
    r.child("/", child: (_) => const AboutPage());
    r.child("/logs", child: (_) => const LogsPage());
    r.child(
      "/license",
      child: (_) => LicensePage(
        applicationName: '看影音',
        applicationVersion: displayVersionForPlatform(
          AppVersion.current,
          detectAppPlatform().kind,
        ),
        applicationLegalese: '开源许可证',
      ),
    );
  }
}
