import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/app/startup_landing.dart';
import 'package:kanyingyin/pages/menu/menu.dart';

class IndexPage extends StatefulWidget {
  //const IndexPage({super.key});
  const IndexPage({super.key});

  @override
  State<IndexPage> createState() => _IndexPageState();
}

class _IndexPageState extends State<IndexPage> with WidgetsBindingObserver {
  @override
  Widget build(BuildContext context) {
    return const StartupPrompts(child: ScaffoldMenu());
  }
}
