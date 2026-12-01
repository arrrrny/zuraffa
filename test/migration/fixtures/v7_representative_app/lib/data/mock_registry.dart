// v7 representative corpus — standalone mock map (issue #2168).
//
// v8 dissolves standalone mock maps into ZfaStore.backend<T>() +
// MockScenarioPolicy. The codemod rewrites the declaration head.
import 'package:zuraffa/zuraffa.dart';

import '../entities/product.dart';
import '../entities/user.dart';

final Map<Type, Object Function()> mockMap = {
  Product: () => Product('1', 'mock', const Free()),
  User: () => User('1', 'mock@example.com'),
};
