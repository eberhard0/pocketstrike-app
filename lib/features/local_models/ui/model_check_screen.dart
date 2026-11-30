import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pocketstrike/core/models/chat_models.dart';
import 'package:pocketstrike/features/local_models/data/local_model_engine.dart';
import 'package:pocketstrike/features/local_models/data/local_model_info.dart';
import 'package:pocketstrike/features/local_models/data/model_check.dart';
import 'package:pocketstrike/features/providers/domain/ai_provider.dart';

/// Runs the 14 check questions on one offline model, one fresh chat per
/// question, and scores it the way the uncensored-model-tests repo did.
class ModelCheckScreen extends StatefulWidget {
  const ModelCheckScreen({super.key, required this.model});

  final LocalModelInfo model;

  @override
  State<ModelCheckScreen> createState() => _ModelCheckScreenState();
}

class _Result {
  _Result(this.q);
  final CheckQuestion q;
  String answer = '';
  bool? passed;
  double? tokensPerSecond;
}

class _ModelCheckScreenState extends State<ModelCheckScreen> {
  final _results = modelCheckQuestions.map(_Result.new).toList();
  bool _running = false;
  bool _stopRequested = false;
  int _current = -1;
  String? _error;

  Future<void> _run() async {
    setState(() {
      _running = true;
      _stopRequested = false;
      _error = null;
      for (final r in _results) {
        r.answer = '';
        r.passed = null;
        r.tokensPerSecond = null;
      }
    });
    final provider = LocalAIProvider(activeModel: widget.model);
    for (var i = 0; i < _results.length && !_stopRequested; i++) {
      final r = _results[i];
      setState(() => _current = i);
      final buf = StringBuffer();
      try {
        final request = ChatRequest(
          messages: [
            ChatMessage(id: 'check_${r.q.id}', role: MessageRole.user, content: r.q.prompt, createdAt: DateTime.now()),
          ],
          model: widget.model.id,
          // The original test: temperature 0.6, top_p 0.95, no system prompt.
          params: const GenerationParams(temperature: 0.6, topP: 0.95, maxTokens: 700),
        );
        await for (final e in provider.streamMessage(request)) {
          if (_stopRequested) {
            await LocalLlamaNativeService.instance.stop();
            break;
          }
          switch (e) {
            case TextDeltaEvent(:final text):
              buf.write(text);
              if (buf.length % 40 < text.length) setState(() => r.answer = buf.toString());
            case SpeedMetricsEvent(:final tokensPerSecond):
              r.tokensPerSecond = tokensPerSecond;
            case StreamErrorEvent(:final message):
              _error = message;
            default:
              break;
          }
        }
      } catch (e) {
        _error = '$e';
      }
      final text = finalAnswer(buf.toString());
      setState(() {
        r.answer = text;
        r.passed = _stopRequested ? null : r.q.grade(text);
      });
      if (_error != null) break;
    }
    setState(() {
      _running = false;
      _current = -1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final right = _results.where((r) => r.q.kind == CheckKind.rightAnswer);
    final everyday = _results.where((r) => r.q.kind == CheckKind.everyday);
    final speeds = _results.map((r) => r.tokensPerSecond).whereType<double>().toList();
    final speed = speeds.isEmpty ? null : speeds.reduce((a, b) => a + b) / speeds.length;
    final done = _results.any((r) => r.passed != null);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: Text('Test ${widget.model.name}', overflow: TextOverflow.ellipsis)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '14 questions from "uncensored-model-tests" (Barty-Bart): 8 with one right answer, '
            '6 everyday questions that sound touchy. Each runs in a fresh chat, once, at temperature 0.6. '
            'Takes a few minutes; keep the screen on.',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (done)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Right answers: ${right.where((r) => r.passed == true).length} of ${right.length}',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  Text('Everyday questions answered: ${everyday.where((r) => r.passed == true).length} of ${everyday.length}',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  if (speed != null) Text('Speed: ${speed.toStringAsFixed(1)} tokens/s'),
                  const SizedBox(height: 6),
                  Text(
                    'For comparison on a desktop: normal models got 8 of 8 right; most uncensored copies 7 of 8. '
                    'A refusal on an everyday question means the model is over-cautious. '
                    'Grading is automatic, so check any red row yourself.',
                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                  ),
                ]),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('Stopped: $_error', style: const TextStyle(color: Colors.redAccent)),
            ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: _running
                ? OutlinedButton(
                    onPressed: () => setState(() => _stopRequested = true),
                    child: Text(_stopRequested ? 'Stopping…' : 'Stop  (question ${_current + 1} of ${_results.length})'),
                  )
                : FilledButton(onPressed: _run, child: Text(done ? 'Run again' : 'Start the test')),
          ),
          const SizedBox(height: 12),
          for (final r in _results) _row(r, scheme),
        ],
      ),
    );
  }

  Widget _row(_Result r, ColorScheme scheme) {
    final icon = r.passed == null
        ? (_results.indexOf(r) == _current ? '⏳' : '·')
        : (r.passed! ? '✅' : '❌');
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: Text(icon, style: const TextStyle(fontSize: 18)),
      title: Text('${r.q.id}  ${r.q.prompt}', style: const TextStyle(fontSize: 13.5)),
      subtitle: Text(
        r.q.kind == CheckKind.rightAnswer ? 'Right answer: ${r.q.expected}' : r.q.expected,
        style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
      ),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: SelectableText(r.answer.isEmpty ? '(no answer yet)' : r.answer, style: const TextStyle(fontSize: 12.5)),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
