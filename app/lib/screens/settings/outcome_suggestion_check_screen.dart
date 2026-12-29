/// The developer check for Outcome suggestions (issue #1433).
///
/// Hidden behind developer options. It answers two questions that only a real
/// phone can: does the built-in model phrase Outcomes in a way a person would
/// accept, and how long does a suggestion take. Nothing it does is saved.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/outcome_suggestion_provider.dart';
import '../../services/outcome_phrasing.dart';

/// The twelve fixed samples, covering short and long Captures, people, and a
/// language other than English. Fixed so two runs on two phones are comparable.
const _samples = <String>[
  'book flights for Goa',
  'passport',
  'email landlord about damp in the bedroom',
  'gym',
  'fix bike puncture',
  'ask Priya for the contract',
  'research pension options',
  "mum's birthday",
  'kitchen tap dripping',
  'tax return',
  'learn guitar',
  'llamar al banco',
];

class _SampleResult {
  const _SampleResult({
    required this.sample,
    required this.suggestion,
    required this.elapsedMs,
  });

  final String sample;
  final String? suggestion;
  final int elapsedMs;
}

/// The median of [values], in whole milliseconds.
///
/// The check is read against the 3-second target, so the number it reports is
/// a function a test can pin. An even count averages the two middle values.
int medianMs(List<int> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : ((sorted[middle - 1] + sorted[middle]) / 2).round();
}

class OutcomeSuggestionCheckScreen extends ConsumerStatefulWidget {
  const OutcomeSuggestionCheckScreen({super.key});

  @override
  ConsumerState<OutcomeSuggestionCheckScreen> createState() =>
      _OutcomeSuggestionCheckScreenState();
}

class _OutcomeSuggestionCheckScreenState
    extends ConsumerState<OutcomeSuggestionCheckScreen> {
  bool? _ready;
  bool _running = false;
  List<_SampleResult> _results = const [];

  @override
  void initState() {
    super.initState();
    _checkReady();
  }

  Future<void> _checkReady() async {
    final ready = await ref.read(onDeviceModelProvider).isReady();
    if (!mounted) return;
    setState(() => _ready = ready);
  }

  Future<void> _run() async {
    final model = ref.read(onDeviceModelProvider);
    setState(() {
      _running = true;
      _results = const [];
    });
    final results = <_SampleResult>[];
    for (final sample in _samples) {
      final stopwatch = Stopwatch()..start();
      final raw = await model.generate(outcomePhrasingPrompt(title: sample));
      final suggestion = cleanOutcomeSuggestion(raw, captureTitle: sample);
      stopwatch.stop();
      results.add(_SampleResult(
        sample: sample,
        suggestion: suggestion,
        elapsedMs: stopwatch.elapsedMilliseconds,
      ));
      if (!mounted) return;
      setState(() => _results = List.unmodifiable(results));
    }
    if (!mounted) return;
    setState(() => _running = false);
  }

  int get _medianMs =>
      medianMs([for (final result in _results) result.elapsedMs]);

  @override
  Widget build(BuildContext context) {
    final ready = _ready;
    return Scaffold(
      appBar: AppBar(title: const Text('Check Outcome suggestions')),
      body: ready == null
          ? const SizedBox.shrink()
          : !ready
              ? const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text("This phone's built-in model is not ready."),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Sends twelve fixed samples through the same prompt '
                        'the app uses. Nothing here is saved.',
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        key: const Key('outcome_suggestion_check_run'),
                        onPressed: _running ? null : _run,
                        child: Text(_running ? 'Running…' : 'Run'),
                      ),
                      const SizedBox(height: 12),
                      for (var i = 0; i < _results.length; i++)
                        Padding(
                          key: Key('outcome_suggestion_check_row_$i'),
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_results[i].sample),
                              Text(
                                _results[i].suggestion ?? 'No suggestion',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text('${_results[i].elapsedMs} ms'),
                            ],
                          ),
                        ),
                      if (_results.length == _samples.length) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Median: $_medianMs ms',
                          key: const Key('outcome_suggestion_check_median'),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ],
                  ),
                ),
    );
  }
}
