import 'dart:io';
import 'dart:typed_data';

import 'package:dart2bytecode/bytecode_generator.dart';
import 'package:dart2bytecode/bytecode_serialization.dart';
import 'package:dart2bytecode/declarations.dart' as bc;
import 'package:dart2bytecode/options.dart';
import 'package:flutter_patcher_kernel_tools/src/shake.dart';
import 'package:front_end/src/api_unstable/vm.dart';
import 'package:kernel/class_hierarchy.dart';
import 'package:kernel/core_types.dart';
import 'package:kernel/kernel.dart';
import 'package:vm/kernel_front_end.dart';

/// Shaking keeps what the program can reach, does not change what it does,
/// and gives way to the complete module when a reference would be missing.
Future<void> main() async {
  final temp = Directory.systemTemp.createTempSync('shake_test');
  try {
    for (final positions in [false, true]) {
      await _check(temp, positions);
    }
  } finally {
    temp.deleteSync(recursive: true);
  }
}

Future<void> _check(Directory temp, bool positions) async {
  final fixture = Directory('test/fixtures/shake').absolute.uri;
  final packages = File('${temp.path}/package_config.json')
    ..writeAsStringSync(
      '{"configVersion":2,"packages":[{"name":"sample",'
      '"rootUri":"$fixture","packageUri":"","languageVersion":"3.13"}]}',
    );
  final sdk = File(Platform.resolvedExecutable).parent.parent.uri;
  final errors = <String>[];
  final options = CompilerOptions()
    ..sdkSummary = sdk.resolve('lib/_internal/vm_platform_strong.dill')
    ..packagesFileUri = packages.uri
    ..embedSourceText = true
    ..onDiagnostic = ((m) => errors.addAll(m.plainTextFormatted))
    ..target = createFrontEndTarget('vm', trackCreationLocations: false);
  final result = await compileToKernel(
    KernelCompilationArguments(
      source: Uri.parse('package:sample/main.dart'),
      options: options,
      includePlatform: false,
      environmentDefines: {},
      aot: false,
      useGlobalTypeFlowAnalysis: false,
    ),
  );
  final component = result.component;
  if (component == null || errors.isNotEmpty) throw StateError('$errors');
  final host = result.loadedLibraries.toSet();
  final module = [
    for (final library in component.libraries)
      if (!host.contains(library)) library,
  ];
  final core = CoreTypes(component);
  ({Uint8List module, bc.Component decoded}) write(List<Library> libraries) {
    final sink = _Sink();
    generateBytecode(
      component,
      sink,
      libraries: libraries,
      hierarchy: ClassHierarchy(component, core),
      coreTypes: core,
      options: BytecodeOptions(emitSourcePositions: positions),
      target: options.target!,
      extraLoadedLibraries: host,
    );
    final bytes = sink.builder.takeBytes();
    return (
      module: bytes,
      decoded: bc.Component.read(BufferedReader(LinkReader(), bytes)),
    );
  }

  Future<String> run(String name) async {
    final dill = '${temp.path}/$name.dill';
    await writeComponentToBinary(component, dill);
    final result = await Process.run(Platform.resolvedExecutable, [dill]);
    if (result.exitCode != 0) throw StateError('$name: ${result.stderr}');
    return result.stdout as String;
  }

  final complete = write(module).module;
  final names = _names(module);
  final printed = await run('complete');

  // Every reference a rule could miss: without its declaration, the module is
  // written complete, exactly as if it had never been shaken.
  final app = module.firstWhere((l) => l.importUri.path == 'sample/main.dart');
  Class cls(String name) => app.classes.firstWhere((c) => c.name == name);
  Member member(Iterable<Member> members, String name) =>
      members.firstWhere((m) => m.name.text == name);
  final late = cls('Late'), json = cls('Json');
  final removals = <String, void Function()>{
    'top': () => app.procedures.remove(member(app.procedures, 'top')),
    'half': () =>
        app.procedures.removeWhere((p) => p.name.text == 'half' && p.isGetter),
    'init': () => late.procedures.remove(member(late.procedures, 'init')),
    'Json': () => json.constructors.clear(),
    'OnlyTested': () => app.classes.remove(cls('OnlyTested')),
  };
  for (final MapEntry(key: name, value: remove) in removals.entries) {
    var calls = 0;
    final broken = emitReachable(component, module, (libraries) {
      // Restored with the lists of what the test expects to be removed too.
      if (calls++ == 0) remove();
      return write(libraries);
    });
    _expect(
      calls == 2 && '${broken.report['skipped']}'.isNotEmpty,
      '$name: missing reference not noticed: ${broken.report}',
    );
    _expect(
      _same(broken.module, complete) &&
          broken.libraries.length == module.length,
      '$name: not the complete module',
    );
    _expect(
      _names(module).length == names.length,
      '$name: declarations not restored',
    );
  }

  final shaken = emitReachable(component, module, write);
  _expect(!shaken.report.containsKey('skipped'), '${shaken.report}');
  _expect(shaken.module.length < complete.length, 'Nothing removed');
  final kept = _names(module);
  bool dead(String name) =>
      name.split('::').last.toLowerCase().startsWith('dead');
  final wrong = {
    for (final name in names)
      if (kept.contains(name) == dead(name)) name,
  };
  _expect(wrong.isEmpty, 'Kept or removed wrongly: $wrong');
  final libraries = shaken.libraries.map((l) => l.importUri.path).toSet();
  _expect(
    libraries.contains('sample/lazy_empty.dart') &&
        !libraries.contains('sample/dead_library.dart'),
    'Libraries: $libraries',
  );
  _expect(await run('shaken') == printed, 'The shaken program differs');
  print(
    'SHAKE_OK positions=$positions ${complete.length}->${shaken.module.length}',
  );
}

void _expect(bool condition, String message) {
  if (!condition) throw StateError(message);
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Declarations as `library::[Class::]name`: without the members of Dead
/// classes, and without what the front end resolves at every use, which stays
/// declared but unused (constants, redirecting factories, lowered helpers).
Set<String> _names(List<Library> module) {
  bool resolved(Member member) =>
      member.name.text.contains('#') ||
      member is Field && member.isConst ||
      member is Procedure && member.isRedirectingFactory;
  return {
    for (final library in module) ...[
      for (final member in library.members)
        if (!resolved(member)) '${library.importUri}::${member.name.text}',
      for (final cls in library.classes) ...[
        '${library.importUri}::${cls.name}',
        if (!cls.name.startsWith('Dead'))
          for (final member in cls.members)
            if (!resolved(member))
              '${library.importUri}::${cls.name}::${member.name.text}',
      ],
    ],
  };
}

class _Sink implements Sink<List<int>> {
  final builder = BytesBuilder();

  @override
  void add(List<int> data) => builder.add(data);

  @override
  void close() {}
}
