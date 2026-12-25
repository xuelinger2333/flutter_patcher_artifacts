import 'package:dart2bytecode/declarations.dart' as bc;
import 'package:dart2bytecode/object_table.dart' show ObjectHandle, ObjectKind;
import 'package:kernel/kernel.dart';

import 'patch_checks.dart' show pragmaNames;

/// A module written by [write] without what none of its entry points reach.
///
/// Every imported library is compiled whole, so a patch would carry all of
/// each package it uses a part of. What stays is decided conservatively: see
/// [_Reachable]. The VM aborts the application on a reference it cannot
/// resolve, so every reference of the written module is looked up in it. When
/// one is missing, or anything else fails, the module is written complete:
/// shaking never decides whether a patch can be made.
///
/// [write] emits and decodes the given libraries.
({T module, List<Library> libraries, Map<String, Object?> report})
emitReachable<T>(
  Component component,
  List<Library> module,
  ({T module, bc.Component decoded}) Function(List<Library>) write,
) {
  final restore = <void Function()>[];
  try {
    final kept = _shake(component, module, restore);
    final references = <String>{};
    final ({T module, bc.Component decoded}) written;
    ObjectHandle.onRead = (handle) {
      final key = _referenceKey(handle);
      if (key != null) references.add(key);
    };
    try {
      written = write(kept);
    } finally {
      ObjectHandle.onRead = null;
    }
    final missing = missingReferences(written.decoded, references, {
      for (final library in module) '${library.importUri}',
    });
    if (missing.isNotEmpty) {
      throw StateError('Removed but referenced: ${missing.join(', ')}');
    }
    return (
      module: written.module,
      libraries: kept,
      report: {'libraries': module.length, 'kept': kept.length},
    );
  } catch (error) {
    for (final undo in restore) {
      undo();
    }
    return (
      module: write(module).module,
      libraries: module,
      report: {'libraries': module.length, 'skipped': '$error'},
    );
  }
}

/// Removes from [module] what is not reachable and returns the libraries
/// still to be written; [restore] puts everything back.
List<Library> _shake(
  Component component,
  List<Library> module,
  List<void Function()> restore,
) {
  final reachable = _Reachable(module);
  void filter<N extends TreeNode>(
    List<N> all,
    Set<TreeNode> kept,
    void Function(List<N>) set,
  ) {
    restore.add(() => set(all));
    set(all.where(kept.contains).toList());
  }

  for (final library in module) {
    for (final cls in library.classes.where(reachable.classes.contains)) {
      filter(
        cls.procedures,
        reachable.members,
        (list) => cls.proceduresInternal = list,
      );
      filter(
        cls.fields,
        reachable.members,
        (list) => cls.fieldsInternal = list,
      );
      filter(
        cls.constructors,
        reachable.members,
        (list) => cls.constructorsInternal = list,
      );
    }
    filter(
      library.procedures,
      reachable.members,
      (list) => library.proceduresInternal = list,
    );
    filter(
      library.fields,
      reachable.members,
      (list) => library.fieldsInternal = list,
    );
    filter(
      library.classes,
      reachable.classes,
      (list) => library.classesInternal = list,
    );
  }
  // With source positions on, a script lists the constructors its constants
  // were evaluated through, for coverage only; they may be gone.
  for (final source in component.uriToSource.values) {
    final covered = source.constantCoverageConstructors;
    if (covered == null) continue;
    restore.add(() => source.constantCoverageConstructors = covered);
    source.constantCoverageConstructors = null;
  }
  return [
    for (final library in module)
      if (library.members.isNotEmpty ||
          library.classes.isNotEmpty ||
          reachable.libraries.contains(library))
        library,
  ];
}

/// What the module's entry points can reach.
///
/// Members and classes with a pragma are entry points: the module's own entry,
/// callbacks the engine starts by name, what native code looks up. A class
/// kept for any reason keeps all its instance members, which dynamic calls,
/// overrides and noSuchMethod may use, and all its constructors, which the
/// generator looks up by name in the superclass. Static members, top-level
/// members and classes are kept when something kept refers to them.
class _Reachable extends RecursiveVisitor {
  _Reachable(List<Library> module) : _module = module.toSet() {
    for (final library in module) {
      library.members.where(_isEntry).forEach(_addMember);
      for (final cls in library.classes) {
        if (_isEntry(cls)) {
          _addClass(cls);
          cls.members.forEach(_addMember);
        } else {
          cls.members.where(_isEntry).forEach(_addMember);
        }
      }
    }
    while (_pending.isNotEmpty) {
      _pending.removeLast().accept(this);
    }
  }

  final Set<Library> _module;
  final _pending = <Member>[];
  final _constants = <Constant>{};
  final members = <Member>{};
  final classes = <Class>{};

  /// Deferred libraries: loading one names it, even when nothing in it is used.
  final libraries = <Library>{};

  static bool _isEntry(Annotatable node) => pragmaNames(node).isNotEmpty;

  void _addMember(Member member) {
    if (!_module.contains(member.enclosingLibrary) || !members.add(member)) {
      return;
    }
    _pending.add(member);
    if (member is Procedure) {
      final target = member.stubTarget;
      if (target != null) _addMember(target);
      member.signatureType?.accept(this);
    }
    final cls = member.enclosingClass;
    if (cls != null) _addClass(cls);
  }

  void _addClass(Class cls) {
    if (!_module.contains(cls.enclosingLibrary) || !classes.add(cls)) return;
    cls.supertype?.accept(this);
    cls.mixedInType?.accept(this);
    for (final type in cls.implementedTypes) {
      type.accept(this);
    }
    for (final parameter in cls.typeParameters) {
      parameter.accept(this);
    }
    for (final annotation in cls.annotations) {
      annotation.accept(this);
    }
    for (final member in cls.members) {
      if (member.isInstanceMember || member is Constructor) _addMember(member);
    }
  }

  @override
  void defaultMemberReference(Member node) => _addMember(node);

  @override
  void visitClassReference(Class node) => _addClass(node);

  @override
  void visitInterfaceType(InterfaceType node) {
    _addClass(node.classNode);
    super.visitInterfaceType(node);
  }

  @override
  void visitSupertype(Supertype node) {
    _addClass(node.classNode);
    super.visitSupertype(node);
  }

  @override
  void visitExtensionType(ExtensionType node) {
    node.extensionTypeErasure.accept(this);
    super.visitExtensionType(node);
  }

  @override
  void visitLoadLibrary(LoadLibrary node) {
    libraries.add(node.import.targetLibrary);
    super.visitLoadLibrary(node);
  }

  @override
  void visitCheckLibraryIsLoaded(CheckLibraryIsLoaded node) {
    libraries.add(node.import.targetLibrary);
    super.visitCheckLibraryIsLoaded(node);
  }

  @override
  void defaultConstantReference(Constant node) {
    if (_constants.add(node)) node.visitChildren(this);
  }
}

/// The [references] to a library of [uris] that nothing in [module] declares,
/// as `library`, `library::Class` or `library::Class::member`.
List<String> missingReferences(
  bc.Component module,
  Set<String> references,
  Set<String> uris,
) {
  final declared = <String>{};
  for (final library in module.libraries) {
    final uri = _text(library.importUri!);
    declared.add(uri);
    for (final cls in library.classes) {
      final key = '$uri::${_text(cls.name!)}';
      declared.add(key);
      for (final field in cls.members.fields) {
        for (final name in [field.name, field.getterName, field.setterName]) {
          if (name != null) declared.add('$key::${_text(name)}');
        }
      }
      for (final function in cls.members.functions) {
        final name = _text(function.name);
        // The VM makes the getter that tears an instance method off.
        declared.addAll(['$key::$name', '$key::get:$name']);
      }
    }
  }
  return [
    for (final reference in references.difference(declared))
      if (uris.contains(reference.split('::').first)) reference,
  ]..sort();
}

/// [handle] as [missingReferences] takes it; null for what names no
/// declaration. The handle classes are private to dart2bytecode.
String? _referenceKey(ObjectHandle handle) {
  final dynamic it = handle;
  String library(dynamic it) => _text(it.uri as ObjectHandle);
  String cls(dynamic it) =>
      '${library(it.library)}::${_text(it.name as ObjectHandle)}';
  return switch (handle.kind) {
    ObjectKind.kLibrary => library(it),
    ObjectKind.kClass => cls(it),
    ObjectKind.kMember =>
      '${cls(it.parent)}::${_text(it.name as ObjectHandle)}',
    _ => null,
  };
}

String _text(ObjectHandle handle) {
  final dynamic it = handle;
  return (handle.kind == ObjectKind.kName ? it.name : it.value) as String;
}
