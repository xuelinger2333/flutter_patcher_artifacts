// Language features whose reachability is easy to get wrong. shake_test.dart
// runs this program complete and shaken and compares what it prints; only
// names starting with Dead or dead may be removed.
import 'dart:async';
import 'dart:convert';

import 'dead_library.dart';
import 'lazy.dart' deferred as lazy;
import 'lazy_empty.dart' deferred as empty;

@pragma('vm:entry-point')
void background() {
  print(UsedInBackground().x);
}

class UsedInBackground {
  int x = helper();
  static int helper() => 3;
}

@pragma('vm:entry-point')
class Native {
  Native.make();
  static void cb() {}
  void m() {}
}

abstract class Base {
  final int v;
  Base.named(this.v);
  Base() : v = 0;
  String hi() => 'base$v';
}

mixin M on Base {
  int extra = 5;
  @override
  String hi() => 'M$extra${super.hi()}';
  set s(int x) {
    extra = x;
  }
}
mixin N {
  String get n => 'n';
  String over() => 'N';
}

class Mix extends Base with M, N {
  Mix.named(int x) : super.named(x);
  @override
  String over() => super.over() + n;
}

class Alias = Base with M;

class Mix2 extends Alias {
  Mix2.named() : super.named(9);
}

class Mix3 extends Alias {
  Mix3();
}

enum E<T extends num> implements Comparable<E> {
  a<int>(1),
  b<double>(2.5);

  const E(this.t);
  final T t;
  static E pick(String s) => E.values.byName(s);
  @override
  int compareTo(E o) => index - o.index;
}

extension type Id(int raw) implements int {
  Id.of(String s) : raw = int.parse(s);
  Id next() => Id(raw + 1);
  static final zero = Id(0);
}

extension Ext on String {
  String twice() => this + this;
  static String st() => 's';
  int get len2 => length * 2;
}

extension type const XC(int q) {
  const XC.k() : q = 4;
}

class Red {
  factory Red(int x) = RedImpl;
  factory Red.o() = RedImpl.other;
  int get g => 1;
}

class RedImpl implements Red {
  RedImpl(int x);
  RedImpl.other();
  @override
  int get g => 2;
}

class C1 {
  const C1(this.l);
  final List<Object> l;
}

class C2 {
  const C2({this.f = top});
  final int Function(int) f;
}

int top(int x) => x;
T gen<T>(T x) => x;
typedef F<T> = Map<T, OnlyInTypedef>;

class OnlyInTypedef {}

class OnlyInCast {}

class OnlyBound {}

class G<T extends OnlyBound> {
  static T2 id<T2>(T2 x) => x;
  G();
  G.n();
}

class Cov {
  void f(covariant Object o) {}
  void g(num x) {}
}

class Cov2 extends Cov {
  @override
  void f(String o) {}
}

class I2 {
  void g(covariant num x) {}
}

class Cov3 extends Cov implements I2 {}

class NSM {
  @override
  dynamic noSuchMethod(Invocation i) => 'nsm';
}

class NSMI extends NSM implements Cov {}

class Late {
  late final int z = compute();
  static late String s;
  int compute() => 1;
  static int counter = init();
  static int init() => 7;
}

class Json {
  Json(this.a);
  final int a;
  Map<String, Object?> toJson() => {'a': a};
}

class It extends Iterable<int> {
  @override
  Iterator<int> get iterator => gen0().iterator;
  Iterable<int> gen0() sync* {
    yield 1;
    yield* [2];
  }
}

sealed class S {}

class S1 extends S {
  final int x;
  S1(this.x);
}

class S2 extends S {
  S2({required this.y});
  final String y;
}

String sw(S s) => switch (s) {
  S1(:final x) when x > 1 => 'a$x',
  S1() => 'b',
  S2(:final y) => y,
};

class MyErr implements Exception {
  MyErr(this.m);
  final String m;
  @override
  String toString() => m;
}

Stream<int> ticks() async* {
  yield 1;
  await for (final x in Stream.value(2)) yield x;
}

@pragma("vm:entry-point")
Future<void> main() async {
  background();
  more();
  print(Mix.named(1)..s = 2);
  print(
    Mix.named(1).hi() + Mix.named(2).over() + Mix2.named().hi() + Mix3().hi(),
  );
  print(E.pick('a').compareTo(E.b));
  print(Id.of('3').next() + Id.zero);
  print('a'.twice() + Ext.st());
  print('a'.len2);
  print(const XC.k().q);
  print(Red(1).g + Red.o().g);
  print(const C1([C2(), C2(f: top), 'x']));
  final t = gen<int>;
  print(t(2));
  final mk = RedImpl.other;
  print(mk().g);
  final mk2 = Red.new;
  print(mk2(2));
  print(F<String>);
  final F<int> m = {};
  print(m);
  Object o = 1;
  try {
    print(o as OnlyInCast);
  } catch (e) {
    print(e);
  }
  print(G<OnlyBound>());
  print([G<OnlyBound>.n].length);
  print(G.id<List<OnlyBound>>([]));
  Cov c = Cov2();
  try {
    c.f(1);
  } catch (e) {
    print('cov');
  }
  (Cov3() as dynamic).g(1);
  print((NSMI() as dynamic).foo());
  NSMI().f(1);
  print(Late().z + Late.counter);
  Late.s = 'q';
  print(Late.s);
  print(jsonEncode(Json(3)));
  print(It().toList());
  print(sw(S1(2)) + sw(S2(y: 'z')));
  try {
    throw MyErr('boom');
  } on MyErr catch (e, st) {
    print('$e ${st.toString().isNotEmpty}');
  }
  await for (final x in ticks()) print(x);
  final (int a, {String b}) r = (1, b: 'x');
  print(r.b);
  await lazy.loadLibrary();
  print(lazy.lazyValue());
  await empty.loadLibrary();
  print('a'.twice.call());
  void local<T extends OnlyBound>(T? x) => print(T);
  local<OnlyBound>(null);
  await Future.wait([Future.value(1)]);
  print(Function.apply(top, [1]));
}

// A getter used without the setter of the same name, and the reverse.
int stored = 1;
int get half => stored;
set half(int x) {
  stored = deadSetterOnly(x);
}

int deadSetterOnly(int x) => x;
int get deadGetterOnly => 0;
set onlySet(int x) {
  stored = x;
}

class OnlyCaught implements Exception {}

class OnlyTested {}

class OnlyLiteral {}

class ByName {
  ByName({this.a = constantOnly});
  final Object a;
}

const constantOnly = <Object>{Key('k'), topTearOff};

class Key {
  const Key(this.k);
  final String k;
}

void topTearOff() {}

class SuperP extends Base {
  SuperP(super.v) : super.named();
}

class Lazy2 {
  static final instance = Lazy2._();
  Lazy2._();
  factory Lazy2() => instance;
  dynamic any(dynamic x) => x.shout();
}

class Loud {
  String shout() => helperOfLoud();
}

String helperOfLoud() => 'loud';

class DeadA {
  static final x = DeadB();
}

class DeadB {
  void f() {}
}

void deadFunction() {
  DeadA.x.f();
  deadLibraryFunction();
}

int deadField = 3;

enum DeadEnum { a, b }

mixin DeadMixin {}

class HalfUsed {
  static int used() => 1;
  static int deadStatic() => deadField;
  static final deadLazy = DeadA();
}

@pragma('vm:entry-point')
void more() {
  print(half);
  onlySet = 4;
  print(stored);
  try {
    throw OnlyCaught();
  } on OnlyCaught {
    print('caught');
  }
  final Object o = 1;
  print(o is OnlyTested);
  print(OnlyLiteral);
  print((ByName().a as Set).length);
  final tornOff = Loud().shout;
  print(tornOff());
  print(SuperP(8).v);
  print(Lazy2().any(Loud()));
  print(HalfUsed.used());
}
