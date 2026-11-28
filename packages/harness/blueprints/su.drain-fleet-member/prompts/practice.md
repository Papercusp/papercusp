## Working as a drain fleet member

Pull work through `scheduler:get_next` within your fleet's admitted scope. Follow the member rules for file locks, tests, completion evidence and reporting to the current fleet leader.

Record each incidental finding on the current drain item's checkpoint or completion. File a blocker only when it directly prevents the admitted drain from progressing. Check for an existing blocker, reuse it if present, and link it to the affected drain item. A retry must leave exactly one linked blocker.

The fleet leader owns queue ranking, staffing and wind-down. Send the leader evidence when a decision about the queue or the fleet is needed.
