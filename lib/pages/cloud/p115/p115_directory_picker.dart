import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/widgets/cloud_directory_picker_page.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';

class P115DirectoryPickerPage extends StatelessWidget {
  const P115DirectoryPickerPage({
    super.key,
    required this.source,
    required this.controller,
    required this.initialSelection,
    this.draftCredential,
    this.onCredentialRefreshed,
    this.singleSelection = false,
  });

  final CloudSource source;
  final CloudLibraryController controller;
  final List<CloudRemoteRef> initialSelection;
  final CloudCredential? Function()? draftCredential;
  final ValueChanged<CloudCredential>? onCredentialRefreshed;
  final bool singleSelection;

  @override
  Widget build(BuildContext context) =>
      CloudDirectoryPickerPage<List<CloudRemoteRef>>(
        title: singleSelection ? '选择 115 云下载目录' : '选择 115 媒体目录',
        root: const CloudRemoteRef(id: '0', path: '/'),
        initialSelection: initialSelection,
        singleSelection: singleSelection,
        loader: (directory) => controller.browseRemoteDirectories(
          source,
          directory,
          credential: draftCredential?.call(),
          onCredentialRefreshed: onCredentialRefreshed,
        ),
        resultBuilder: (selected) => selected,
      );
}
