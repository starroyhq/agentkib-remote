import 'package:agentkib_client/agentkib_client.dart';

/// Mirrors @agentkib/session-catalog: only explicit internal origins are hidden.
/// Unknown origins and ordinary forks remain discoverable; titles are not proof
/// of a subagent relationship.
bool isSessionVisible(SessionSummary session) =>
    session.origin != 'auxiliary' && session.origin != 'execution';
