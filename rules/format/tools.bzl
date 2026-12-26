"""Compatibility load for consumers declaring a local formatter repository."""

load("//rules/private:source_tools.bzl", _local_tool = "local_tool")

local_formatter = _local_tool
