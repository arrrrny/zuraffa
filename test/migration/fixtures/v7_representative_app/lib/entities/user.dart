// v7 representative corpus — cross-file inherited id (issue #2168).
//
// `User` inherits `id` from a base declared in another file. The codemod must
// resolve this without rewriting either file's identity handling.
import 'package:zuraffa/zuraffa.dart';

import '../entities/product.dart';

abstract class Identified {
  String get id;
}

class User extends Identified {
  @override
  final String id;
  final String email;
  User(this.id, this.email);

  factory User.fromJson(Map<String, dynamic> json) =>
      User(json['id'] as String, json['email'] as String);
}
