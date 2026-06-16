from __future__ import annotations


def format_submission(trace: dict, task_metadata: dict) -> dict:
    """
    Pure function. Same trace + task_metadata → same submission, always.
    Extracts the last SQL executed via sql_execution tool from the trace,
    packages it as the input format expected by eval_bird_interact_batch.
    No evaluation logic. Format translation only.
    """
    if not task_metadata:
        raise ValueError("task_metadata is required for BIRD-Interact format_submission")

    # Extract the final submitted SQL from the trace.
    # submit_sql takes precedence over execute_sql: agents trial-and-error
    # with execute_sql, then call submit_sql for their definitive answer.
    # If the agent never called submit_sql, fall back to the last execute_sql.
    submit_sqls: list[str] = []
    exec_sqls: list[str] = []
    for turn in trace.get("turns", []):
        for call in turn.get("mcp_calls", []):
            sql = (call.get("input") or {}).get("sql")
            if not isinstance(sql, str):
                continue
            tool = call.get("tool", "")
            if tool == "submit_sql":
                submit_sqls.append(sql)
            elif tool == "execute_sql":
                exec_sqls.append(sql)
    pred_sqls = [submit_sqls[-1]] if submit_sqls else ([exec_sqls[-1]] if exec_sqls else [])

    instance_id = task_metadata.get("instance_id", trace.get("task_id", ""))
    selected_database = task_metadata.get("selected_database", "")
    sol_sql = task_metadata.get("sol_sql", [])
    test_cases = task_metadata.get("test_cases", [])
    preprocess_sql = task_metadata.get("preprocess_sql", [])
    clean_up_sqls = task_metadata.get("clean_up_sqls", [])
    conditions = task_metadata.get("conditions")

    return {
        "instance_id": instance_id,
        "selected_database": selected_database,
        "pred_sqls": pred_sqls,
        "sol_sql": sol_sql,
        "test_cases": test_cases,
        "preprocess_sql": preprocess_sql,
        "clean_up_sqls": clean_up_sqls,
        "conditions": conditions,
    }
