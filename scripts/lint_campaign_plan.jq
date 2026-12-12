# A snapshot consists of one manifest and compact publication/queue receipts
# per participating campaign. Published receipts are terminal, even if a
# historical coordination edge is subsequently added.
def reference($name; $id): $name + "#" + $id;

def descendants($reverse; $start):
    {seen: [], frontier: [$start]}
    | until(.frontier == [];
        .seen = ((.seen + .frontier) | unique)
        | .frontier = ([.frontier[] as $node | $reverse[$node][]?] | unique) - .seen)
    | .seen - [$start];

# Peel every node that can be reached in dependency order. The residual
# contains cycles and their dependants, not unrelated blocked prerequisites.
def cycle_blocked:
    until(. as $remaining | all(.[]; any(.[]; $remaining[.] != null));
        . as $remaining | with_entries(select(any(.value[]; $remaining[.] != null))))
    | keys;

[.[] as $campaign | $campaign.tasks[] |
    {key: reference($campaign.name; .id),
     value: [.depends[] | reference($campaign.name; .)]}] as $entries
| if ($entries | length) != ($entries | map(.key) | unique | length) then
    error("duplicate campaign issue reference")
  else . end
| ([.[] as $campaign | $campaign.tasks[] |
    {key: reference($campaign.name; .id), value: (if has("priority") then .priority else 100 end)}]
    | from_entries) as $levels
| if any($levels[]; type != "number" or . < 0 or . > 1000 or floor != .) then
    error("task priority must be an integer from 0 to 1000")
  else . end
| ($entries | from_entries) as $local
| (reduce $gates[] as $gate ($local;
    if (.[$gate.issue] == null) then error("unknown gate target: " + $gate.issue)
    else .[$gate.issue] = ((.[$gate.issue] + $gate.requires) | unique) end)) as $graph
| if any($graph[] | .[]; $graph[.] == null) then
    error("unknown campaign prerequisite: " +
        ([$graph[] | .[] | select($graph[.] == null)] | unique | join(", ")))
  else . end
| if any($priorities[]; $graph[.] == null) then
    error("unknown validation priority: " +
        ([$priorities[] | select($graph[.] == null)] | join(", ")))
  else . end
| [.[] as $campaign | $campaign.queue[] |
    . + {campaign: $campaign.name, reference: reference($campaign.name; .issue)}] as $receipts
| if any($receipts[]; $graph[.reference] == null) then
    error("queue receipt refers to an unknown issue")
  else . end
| ([$receipts[] | select(.status == "published") | .reference] | unique) as $done
| ([.[] as $campaign | $campaign.tasks[] | select(has("retired"))
    | reference($campaign.name; .id)]) as $retired
| ($graph | with_entries(select(.key as $key | (($done + $retired) | index($key)) == null))
    | map_values(. - $done)) as $remaining
| (reduce ($remaining | to_entries[]) as $task ({};
    reduce $task.value[] as $dep (.;
        .[$dep] = ((.[$dep] // []) + [$task.key])))) as $reverse
| ($remaining | cycle_blocked) as $cycles
# Calculate each unfinished task once; worker claims and publication share
# the same priority inheritance, including cross-repository prerequisites.
| ([$remaining | keys[] as $key
    | descendants($reverse; $key) as $dependants
    | (first($priorities | to_entries[]
        | .value as $target
        | select((($done + $retired) | index($target)) == null and
            ($target == $key or ($dependants | index($target)) != null))
        | {rank: (.key + 1), target: .value}) // null) as $priority
    | {key: $key, value: {
           waiting_for: ($graph[$key] - $done),
           impact: ($dependants | length),
           task_priority: $levels[$key],
           effective_priority: ([$key, $dependants[]] | map($levels[.]) | min),
           validation_priority: $priority,
           cycle_blocked: ($cycles | index($key) != null)} }]
    | from_entries) as $ranking
| ([$receipts[] | select(.status != "published" and $ranking[.reference] != null)
    | . + $ranking[.reference]]
    | sort_by((.waiting_for != []), (.status != "running"),
              (.validation_priority == null), .validation_priority.rank,
              .effective_priority, -.impact, .campaign, .job)) as $jobs
| {campaign: $current,
   cycle_blocked: $cycles,
   historical_unmet: [$done[] as $key | select(($graph[$key] - $done) != [])
       | {reference: $key, waiting_for: ($graph[$key] - $done)}],
   retired: $retired,
   ranking: $ranking,
   jobs: $jobs,
   next: ([$jobs[] | select(.campaign == $current and .waiting_for == []
       and (.status == "pending" or .status == "running"))][0].job // null)}
