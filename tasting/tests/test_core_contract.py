from tasting.core.contract import is_noop_engine, validate_engine_against_contract


_ENGINE = {
    "engine": {
        "name": "e",
        "version": "1.0",
        "mcp_server_url": "http://localhost/mcp",
        "tools": {
            "retrieval": {"tool_name": "search", "knowledge_id_field": "result.id"},
            "sql_execution": {"tool_name": "exec_sql"},
        },
    }
}

_CONTRACT = {
    "required_roles": {
        "retrieval": {"required_output_fields": ["knowledge_id_field"]},
        "sql_execution": {"required_output_fields": ["tool_name"]},
    }
}


def test_valid_engine_passes():
    assert validate_engine_against_contract(_ENGINE, _CONTRACT) == []


def test_missing_role():
    engine = {"engine": {"tools": {"retrieval": {"tool_name": "s", "knowledge_id_field": "x"}}}}
    errs = validate_engine_against_contract(engine, _CONTRACT)
    assert any("sql_execution" in e for e in errs)


def test_missing_field():
    engine = {
        "engine": {
            "tools": {
                "retrieval": {"tool_name": "s"},
                "sql_execution": {"tool_name": "x"},
            }
        }
    }
    errs = validate_engine_against_contract(engine, _CONTRACT)
    assert any("knowledge_id_field" in e for e in errs)


def test_noop_engine_passes_when_contract_allows():
    noop_engine = {"engine": {"tools": {"retrieval": {"tool_name": "__none__"}}}}
    contract_with_noop = dict(_CONTRACT, allow_noop_baseline=True)
    assert validate_engine_against_contract(noop_engine, contract_with_noop) == []


def test_noop_engine_fails_when_contract_disallows():
    noop_engine = {"engine": {"tools": {"retrieval": {"tool_name": "__none__"}}}}
    errors = validate_engine_against_contract(noop_engine, _CONTRACT)
    assert len(errors) > 0


def test_is_noop_engine_true():
    noop_engine = {"engine": {"tools": {"retrieval": {"tool_name": "__none__"}}}}
    assert is_noop_engine(noop_engine) is True


def test_is_noop_engine_false():
    assert is_noop_engine(_ENGINE) is False


def test_extra_role_allowed():
    import copy
    engine = copy.deepcopy(_ENGINE)
    engine["engine"]["tools"]["tool_use"] = {"tool_name": "extra"}
    assert validate_engine_against_contract(engine, _CONTRACT) == []
