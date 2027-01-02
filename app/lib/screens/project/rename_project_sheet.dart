import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/projects_provider.dart';
import '../../widgets/project_line.dart';
import '../../widgets/project_picker_sheet.dart';

/// Asks for a new name for the Project and saves it.
///
/// The sheet closes before the save: a message behind an open sheet would not
/// be seen. A save that fails offers "Try again".
Future<void> showRenameProjectSheet(
  BuildContext context, {
  required String projectId,
  required String name,
}) async {
  final actions =
      ProviderScope.containerOf(context).read(projectActionsProvider);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final chosen = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Colors.white,
    builder: (context) => Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: _RenameProject(name: name),
    ),
  );
  if (chosen == null) return;

  Future<void> save() async {
    try {
      await actions.rename(projectId, chosen);
    } catch (error, stackTrace) {
      debugPrint('Project rename failed: $error\n$stackTrace');
      if (messenger == null || !messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          key: projectNotSavedSnackBarKey,
          content: const Text(projectNotSavedMessage),
          action: SnackBarAction(
            label: 'Try again',
            onPressed: () => unawaited(save()),
          ),
        ));
    }
  }

  await save();
}

class _RenameProject extends StatefulWidget {
  const _RenameProject({required this.name});

  final String name;

  @override
  State<_RenameProject> createState() => _RenameProjectState();
}

class _RenameProjectState extends State<_RenameProject> {
  late final _field = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  bool get _blank => _field.text.trim().isEmpty;

  void _save() {
    if (!_blank) Navigator.of(context).pop(_field.text);
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Rename Project',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _field,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            inputFormatters: const [ProjectNameLengthFormatter()],
            decoration: const InputDecoration(border: OutlineInputBorder()),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 12),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              TextButton(
                key: const Key('rename_project_save'),
                onPressed: _blank ? null : _save,
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
