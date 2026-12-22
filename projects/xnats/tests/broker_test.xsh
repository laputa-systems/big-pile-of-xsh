##! Native tests for broker routing: fanout, queue fairness and removal.
use broker

type Trace = {state: broker.BrokerState, routes: List[List[Int]]}

pure add_sub(state: broker.BrokerState, conn_id: Int, subject: Str, queue: Str?, sid: Int) -> broker.BrokerState {
  broker.add_sub(state, conn_id, subject, queue, f"{sid}").state
}

pure trace_conns(state: broker.BrokerState, subject: Str, n: Int) -> Trace {
  var cur = state
  var i = 0
  let routes: List[List[Int]] = collect {
    while i < n {
      let route = broker.select_deliveries(cur, subject)
      cur = route.state
      yield [sub.conn_id for sub in route.targets]
      i = i + 1
    }
  }

  {state: cur, routes: routes}
}

test queue_group_round_robin_fairness {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", "workers", 1)
  state = add_sub(state, 2, "jobs", "workers", 1)
  state = add_sub(state, 3, "jobs", "workers", 1)
  let tr = trace_conns(state, "jobs", 7)
  assert tr.routes == [[1], [2], [3], [1], [2], [3], [1]]
}

test queue_groups_and_plain_subscribers_fanout {
  var state = broker.broker_init()
  state = add_sub(state, 10, "jobs", null, 1)
  state = add_sub(state, 1, "jobs", "alpha", 1)
  state = add_sub(state, 2, "jobs", "alpha", 1)
  state = add_sub(state, 3, "jobs", "beta", 1)
  state = add_sub(state, 4, "jobs", "beta", 1)
  state = add_sub(state, 11, ">", null, 1)
  let tr = trace_conns(state, "jobs", 4)
  assert tr.routes == [[10, 1, 3, 11], [10, 2, 4, 11], [10, 1, 3, 11], [10, 2, 4, 11]]
}

test plain_subscriptions_fanout_by_connection_and_sid {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", null, 1)
  state = add_sub(state, 1, "jobs", null, 2)
  state = add_sub(state, 2, "jobs", null, 1)
  let route = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in route.targets] == [1, 1, 2]
  assert [sub.sid for sub in route.targets] == ["1", "2", "1"]
}

test queue_cursor_advances_only_for_matching_group {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", "workers", 1)
  state = add_sub(state, 2, "jobs", "workers", 1)
  state = add_sub(state, 3, "other", "other-q", 1)
  let other = broker.select_deliveries(state, "other")
  assert [sub.conn_id for sub in other.targets] == [3]
  let tr = trace_conns(other.state, "jobs", 2)
  assert tr.routes == [[1], [2]]
}

test queue_group_shares_matching_wildcard_filters {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs.*", "workers", 1)
  state = add_sub(state, 2, "jobs.priority", "workers", 1)
  let tr = trace_conns(state, "jobs.priority", 4)
  assert tr.routes == [[1], [2], [1], [2]]
}

test unsub_removes_member_and_preserves_rotation {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", "workers", 1)
  state = add_sub(state, 2, "jobs", "workers", 2)
  state = add_sub(state, 3, "jobs", "workers", 3)
  let first = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in first.targets] == [1]
  state = broker.drop_sub(first.state, 2, "2")
  assert [sub.conn_id for sub in state.subs] == [1, 3]
  let tr = trace_conns(state, "jobs", 4)
  assert tr.routes == [[3], [1], [3], [1]]
}

test removing_last_group_member_resets_cursor {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", "workers", 1)
  state = add_sub(state, 2, "jobs", "workers", 2)
  let first = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in first.targets] == [1]
  state = broker.drop_sub(first.state, 1, "1")
  let second = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in second.targets] == [2]
  state = broker.drop_sub(second.state, 2, "2")
  assert state.subs.is_empty()
  state = add_sub(state, 4, "jobs", "workers", 4)
  state = add_sub(state, 5, "jobs", "workers", 5)
  let tr = trace_conns(state, "jobs", 3)
  assert tr.routes == [[4], [5], [4]]
}

test connection_removal_only_drops_its_subscriptions {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", "alpha", 1)
  state = add_sub(state, 2, "jobs", "beta", 1)
  state = add_sub(state, 3, "jobs", "alpha", 1)
  state = add_sub(state, 4, "jobs", "beta", 1)
  let first = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in first.targets] == [1, 2]
  state = broker.remove_conn(first.state, 1)
  assert [sub.conn_id for sub in state.subs] == [2, 3, 4]
  let tr = trace_conns(state, "jobs", 4)
  assert tr.routes == [[4, 3], [2, 3], [4, 3], [2, 3]]
}

test plain_unsub_removes_only_that_subscriber {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", null, 1)
  state = add_sub(state, 2, "jobs", null, 1)
  state = add_sub(state, 3, "jobs", null, 1)
  let first = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in first.targets] == [1, 2, 3]
  state = broker.drop_sub(first.state, 2, "1")
  let tr = trace_conns(state, "jobs", 2)
  assert tr.routes == [[1, 3], [1, 3]]
}

test interleaved_subjects_in_one_queue {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs.a", "workers", 1)
  state = add_sub(state, 1, "jobs.a", "workers", 2)
  state = add_sub(state, 2, "jobs.b", "workers", 1)
  state = add_sub(state, 2, "jobs.b", "workers", 2)
  for expected in ["1", "2", "1", "2"] {
    for subject in ["jobs.a", "jobs.b"] {
      let route = broker.select_deliveries(state, subject)
      assert [sub.sid for sub in route.targets] == [expected]
      state = route.state
    }
  }
}

test tail_wildcard_requires_one_or_more_tokens {
  assert ! broker.subject_matches("jobs.>", "jobs")
  assert broker.subject_matches("jobs.>", "jobs.a")
  assert broker.subject_matches("jobs.>", "jobs.a.b")
}

test unsub_max_msgs_is_absolute_after_delivered {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", null, 1)
  let first = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in first.targets] == [1]
  state = broker.unsub(first.state, 1, "1", 3)
  let tr = trace_conns(state, "jobs", 4)
  assert tr.routes == [[1], [1], [], []]
  assert tr.state.subs.is_empty()
}

test unsub_max_msgs_at_or_below_delivered_removes_immediately {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", null, 1)
  state = trace_conns(state, "jobs", 2).state
  state = broker.unsub(state, 1, "1", 2)
  assert state.subs.is_empty()
  assert trace_conns(state, "jobs", 1).routes == [[]]

  state = add_sub(state, 1, "jobs", null, 2)
  state = trace_conns(state, "jobs", 1).state
  state = broker.unsub(state, 1, "2", 0)
  assert state.subs.is_empty()
}

test repeated_unsub_replaces_absolute_limit {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", null, 1)
  state = add_sub(state, 2, "jobs", null, 1)
  state = trace_conns(state, "jobs", 1).state
  state = broker.unsub(state, 1, "1", 5)
  state = broker.unsub(state, 1, "1", 3)
  assert state.subs.len() == 2
  let tr = trace_conns(state, "jobs", 4)
  assert tr.routes == [[1, 2], [1, 2], [2], [2]]
  assert [sub.conn_id for sub in tr.state.subs] == [2]

  state = add_sub(tr.state, 1, "jobs", null, 2)
  state = trace_conns(state, "jobs", 1).state
  state = broker.unsub(state, 1, "2", 2)
  state = broker.unsub(state, 1, "2", 4)
  let raised = trace_conns(state, "jobs", 4)
  assert raised.routes == [[2, 1], [2, 1], [2, 1], [2]]
  assert [sub.conn_id for sub in raised.state.subs] == [2]
}

test unsub_max_msgs_one_delivers_once {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", null, 1)
  state = broker.unsub(state, 1, "1", 1)
  assert state.subs.len() == 1
  let tr = trace_conns(state, "jobs", 2)
  assert tr.routes == [[1], []]
  assert tr.state.subs.is_empty()
}

test unsub_limit_removes_queue_member_and_prunes_cursor {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", "workers", 1)
  state = add_sub(state, 2, "jobs", "workers", 1)
  let first = broker.select_deliveries(state, "jobs")
  assert [sub.conn_id for sub in first.targets] == [1]
  state = broker.unsub(first.state, 1, "1", 2)
  let tr = trace_conns(state, "jobs", 3)
  assert tr.routes == [[2], [1], [2]]
  assert [sub.conn_id for sub in tr.state.subs] == [2]
  # Its turn went with it; the other member keeps the one it had last.
  assert [sub.turn for sub in tr.state.subs] == [4]
}

test duplicate_sid_keeps_original_limit_and_subject {
  var state = add_sub(broker.broker_init(), 1, "jobs", null, 7)
  state = broker.unsub(state, 1, "7", 2)
  state = trace_conns(state, "jobs", 1).state
  state = add_sub(state, 1, "other", null, 7)
  state = add_sub(state, 2, "other", null, 7)
  assert trace_conns(state, "other", 1).routes == [[2]]
  assert trace_conns(state, "jobs", 2).routes == [[1], []]
}

test unsub_unknown_or_after_limit_is_noop {
  var state = broker.broker_init()
  state = add_sub(state, 1, "jobs", null, 1)
  state = broker.unsub(state, 9, "1", 3)
  state = broker.unsub(state, 1, "9", 0)
  assert state.subs.len() == 1
  state = trace_conns(state, "jobs", 1).state
  state = broker.unsub(state, 1, "1", 2)
  assert state.subs.len() == 1
  state = trace_conns(state, "jobs", 1).state
  assert state.subs.is_empty()
  state = broker.unsub(state, 1, "1", 5)
  assert state.subs.is_empty()
  assert state.published == 2
}

test filters_and_literal_subjects {
  for subject in ["a", "a.b", "a.*", "*", ">", "a.>", "a>", "a.>b.c", "*a.b"] {
    assert broker.valid_filter(subject), subject
  }

  for subject in ["", ".", ".a", "a.", "a..b", ">.a", "a.>.b", ">.>"] {
    assert ! broker.valid_filter(subject), subject
  }

  for subject in ["a", "a.b", "a*", "*a.b", "a>", ">>"] {
    assert broker.literal_subject(subject), subject
  }

  for subject in ["", ".", ".a", "a.", "a..b", "*", ">", "a.*.b", "a.>", ">.a"] {
    assert ! broker.literal_subject(subject), subject
  }
}

test a_subject_with_an_empty_token_reaches_nobody {
  let state = broker.add_sub(broker.broker_init(), 1, ">", null, "1").state
  for subject in ["a..b", ".a", "a.", ""] {
    assert broker.select_deliveries(state, subject).targets.is_empty(), subject
  }
}

test excepted_connection_keeps_its_limit_and_its_turn {
  var state = broker.add_sub(broker.broker_init(), 1, "a", null, "1").state
  state = broker.add_sub(state, 1, "a", "q", "2").state
  state = broker.add_sub(state, 2, "a", "q", "3").state
  state = broker.unsub(state, 1, "1", 1)
  let without = broker.select_deliveries(state, "a", except: 1)
  assert [sub.sid for sub in without.targets] == ["3"]
  assert without.state.subs.len() == 3
  let all = broker.select_deliveries(without.state, "a")
  assert [sub.sid for sub in all.targets] == ["1", "2"]
}

test remembered_routes_follow_every_change {
  var state = add_sub(broker.broker_init(), 1, "a.*", null, 1)
  # More subjects than are remembered, each twice.
  for _ in range(2) {
    for i in range(broker.MAX_ROUTES + 3) {
      let tr = trace_conns(state, f"a.{i}", 2)
      assert tr.routes == [[1], [1]]
      assert tr.state.routes.len() <= broker.MAX_ROUTES
      state = tr.state
    }
  }

  state = add_sub(state, 2, "a.1", "q", 1)
  assert trace_conns(state, "a.1", 1).routes == [[1, 2]]
  state = broker.unsub(trace_conns(state, "a.1", 1).state, 1, "1", 0)
  assert trace_conns(state, "a.1", 1).routes == [[2]]
  state = broker.unsub(state, 2, "1", 3)
  assert trace_conns(state, "a.1", 3).routes == [[2], [2], []]
  state = broker.remove_conn(trace_conns(state, "a.1", 1).state, 2)
  assert trace_conns(state, "a.1", 1).routes == [[]]
}
