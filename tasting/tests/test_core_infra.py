import json
import subprocess
from pathlib import Path
from unittest.mock import MagicMock, call, patch

import pytest

from tasting.core import infra


@pytest.fixture
def pkg(tmp_path):
    pkg_path = tmp_path / "test-bench@1.0.0"
    (pkg_path / "infra").mkdir(parents=True)
    (pkg_path / "benchmark.yaml").write_text(
        "name: test-bench\nversion: '1.0.0'\nfamily: test\n"
        "description: T\neval_commit: abc1234\n"
        "supported_slices: [all]\nrequired_engine_roles: []\n"
    )
    (pkg_path / "infra" / "docker-compose.yml").write_text("services: {}\n")
    (pkg_path / "infra" / "seed.sh").write_text("#!/bin/bash\necho ok\n")
    return pkg_path


@patch("tasting.core.infra._compose_owns_port", return_value=True)
@patch("tasting.core.infra.subprocess.run")
@patch("tasting.core.infra._wait_for_healthy")
def test_bring_up_calls_compose_and_seed(mock_wait, mock_run, mock_owns, pkg):
    mock_run.return_value = MagicMock(returncode=0, stdout="ok", stderr="")
    infra.bring_up(pkg)
    # First call: docker compose up -d
    first = mock_run.call_args_list[0]
    assert "up" in first[0][0]
    assert "-d" in first[0][0]
    # Second call: bash seed.sh
    second = mock_run.call_args_list[1]
    assert "seed.sh" in second[0][0][1]
    mock_wait.assert_called_once()


@patch("tasting.core.infra.subprocess.run")
def test_tear_down_runs_compose_down(mock_run, pkg):
    mock_run.return_value = MagicMock(returncode=0)
    infra.tear_down(pkg)
    cmd = mock_run.call_args[0][0]
    assert "down" in cmd


@patch("tasting.core.infra.subprocess.run")
def test_tear_down_does_not_raise_on_failure(mock_run, pkg):
    mock_run.side_effect = subprocess.CalledProcessError(1, "docker")
    infra.tear_down(pkg)  # must not raise


@patch("tasting.core.infra._compose_owns_port", return_value=True)
@patch("tasting.core.infra.subprocess.run")
@patch("tasting.core.infra._wait_for_healthy")
def test_project_name_is_pinned(mock_wait, mock_run, mock_owns, pkg):
    mock_run.return_value = MagicMock(returncode=0, stdout="ok", stderr="")
    infra.bring_up(pkg)
    first_cmd = mock_run.call_args_list[0][0][0]
    assert "tasting-test-bench" in " ".join(first_cmd)
