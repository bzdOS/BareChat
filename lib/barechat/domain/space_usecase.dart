// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SPACE_USECASE
/// purpose: Space hierarchy management — create spaces, add/remove rooms as
/// children of a space, and read the real `m.space.child` hierarchy
/// (via/suggested/order) through the Rust FFI state-event primitives
/// (barechat_create_space/add_space_child/remove_space_child/
/// get_space_children). Depends on [MatrixBackend] like the other use cases
/// (dependency inversion — domain never depends on the backend/UI layers).
// END_SPACE_USECASE
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';

class SpaceUseCase {
  final MatrixBackend _backend;
  SpaceUseCase(this._backend);

  /// Create a new space (a room with `creation_content.type: "m.space"`).
  /// REQ-ROOM-001.
  Future<String?> createSpace({
    String? name,
    String? topic,
    List<String>? inviteUserIds,
  }) => _backend.createSpace(
    name: name,
    topic: topic,
    inviteUserIds: inviteUserIds,
  );

  /// The full `m.space.child` list for a space, with `via`/`suggested`/
  /// `order` — REQ-ROOM-002/007/013.
  Future<List<BCSpaceChild>> getChildren(String spaceId) =>
      _backend.getSpaceChildren(spaceId);

  /// Add (or update — e.g. toggle `suggested`) [childRoomId] as a child of
  /// [spaceId]. Rejects a space being added as a child of itself before even
  /// reaching the FFI call, so the error is instant (REQ-ROOM-001); the Rust
  /// side enforces the same check authoritatively regardless of call site.
  Future<void> addChild(
    String spaceId,
    String childRoomId, {
    bool suggested = false,
    String? order,
  }) async {
    if (spaceId == childRoomId) {
      throw ArgumentError('A space cannot be added as a child of itself.');
    }
    return _backend.addSpaceChild(
      spaceId,
      childRoomId,
      suggested: suggested,
      order: order,
    );
  }

  /// Remove a room from a space (REQ-ROOM-004). The room itself is
  /// untouched — only the hierarchy relation is cleared.
  Future<void> removeChild(String spaceId, String childRoomId) =>
      _backend.removeSpaceChild(spaceId, childRoomId);

  /// Whether the own user may manage [space]'s hierarchy (add/remove/suggest
  /// children) or create rooms within it (REQ-ROOM-009). The core decides it
  /// from the room's power levels (the level for `m.space.child`, else
  /// `state_default`); unknown means no.
  static bool canManage(BCRoom? space) =>
      space?.ownPermissions?.canManageSpaceChildren ?? false;
}
