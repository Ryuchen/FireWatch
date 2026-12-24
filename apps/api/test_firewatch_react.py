"""Unit tests for the ReAct runtime loop, tool validation, feedback and budgets."""

import json
import unittest
from unittest.mock import patch

import httpx

from firewatch_models import ModelConfig
from firewatch_react import ReactAgentError, ReactTool, run_react_agent


class FakeModelServer:
    def __init__(self, script):
        self.script = list(script)
        self.requests = []

    def handler(self, request):
        payload = json.loads(request.content.decode())
        self.requests.append(payload)
        if isinstance(self.script[0], Exception):
            raise self.script.pop(0)
        item = self.script.pop(0)
        text = item if isinstance(item, str) else json.dumps(item, ensure_ascii=False)
        return httpx.Response(200, json={"choices": [{"message": {"role": "assistant", "content": text}}]})


class ReactRuntimeTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.config = ModelConfig("custom", "https://mock.local/v1", "test-llm", "key")
        self.final_schema = {"type": "object", "required": ["answer"], "properties": {"answer": {"type": "integer"}}}

    async def run_script(self, script, tools=None, **kwargs):
        server = FakeModelServer(script)
        transport = httpx.MockTransport(server.handler)
        with patch("firewatch_react.model_client", lambda: httpx.AsyncClient(transport=transport)):
            result = await run_react_agent(
                role_name="alpha", instructions="测试角色", task={"goal": "求值"},
                tools=tools or [], final_schema=self.final_schema, model_config=self.config, **kwargs)
        return result, server

    async def test_multi_turn_tool_call_observation_then_final(self):
        seen_args = []

        async def double_tool(args):
            seen_args.append(args)
            return {"doubled": args["n"] * 2}

        tool = ReactTool("double", "计算两倍",
                         {"type": "object", "required": ["n"],
                          "properties": {"n": {"type": "number"}}, "additionalProperties": False},
                         double_tool)
        result, server = await self.run_script([
            {"thought": "先算两倍", "action": "double", "arguments": {"n": 4}},
            {"thought": "得到8，最终回答", "final": {"answer": 8}},
        ], [tool])
        self.assertEqual(result["final"], {"answer": 8})
        self.assertEqual(result["steps"], 2)
        self.assertEqual(result["tool_calls"], 1)
        self.assertEqual(seen_args, [{"n": 4}])
        second_msgs = server.requests[1]["messages"]
        self.assertEqual(second_msgs[2]["role"], "assistant")
        self.assertEqual(second_msgs[3]["role"], "user")
        obs = json.loads(second_msgs[3]["content"])["observation"]
        self.assertEqual(obs["result"], {"doubled": 8})
        self.assertIn("[REACT_ROLE:alpha]", second_msgs[0]["content"])

    async def test_bad_tool_arguments_and_unknown_tool_fed_back_for_self_correction(self):
        tool = ReactTool("add", "加法", {"type": "object", "required": ["x"], "properties": {"x": {"type": "number"}}},
                         lambda args: {"sum": args["x"] + 1})
        result, server = await self.run_script([
            {"thought": "先试试未知工具", "action": "hack", "arguments": {}},
            {"thought": "补正确工具但参数错", "action": "add", "arguments": {"x": "bad"}},
            {"thought": "修正参数", "action": "add", "arguments": {"x": 5}},
            {"thought": "完成", "final": {"answer": 6}},
        ], [tool])
        self.assertEqual(result["final"], {"answer": 6})
        self.assertEqual(result["tool_calls"], 1)
        third_user_msgs = [m["content"] for m in server.requests[2]["messages"] if m["role"] == "user"]
        joined = " ".join(third_user_msgs)
        self.assertIn("工具参数校验失败", joined)

    async def test_invalid_final_schema_retries_until_valid(self):
        result, _ = await self.run_script([
            {"thought": "类型错", "final": {"answer": "not-int"}},
            {"thought": "修正", "final": {"answer": 42}},
        ])
        self.assertEqual(result["final"], {"answer": 42})
        self.assertEqual(result["trace"][0]["kind"], "final_error")

    async def test_step_budget_exhaustion_raises_with_trace(self):
        tool = ReactTool("ping", "空转", {"type": "object"}, lambda args: {"pong": 1})
        with self.assertRaises(ReactAgentError) as ctx:
            await self.run_script([
                {"thought": "1", "action": "ping", "arguments": {}},
                {"thought": "2", "action": "ping", "arguments": {}},
            ], [tool], max_steps=2)
        self.assertIn("超过最大步数", str(ctx.exception))
        self.assertEqual(len(ctx.exception.trace), 2)

    async def test_model_http_503_does_not_fake_reasoning(self):
        server = FakeModelServer([httpx.HTTPStatusError("err", request=httpx.Request("POST", "https://mock.local"),
                                                     response=httpx.Response(503))] * 5)

        def handler(request):
            server.requests.append(json.loads(request.content.decode()))
            return httpx.Response(503, json={"error": "down"})

        with patch("firewatch_react.model_client", lambda: httpx.AsyncClient(transport=httpx.MockTransport(handler))):
            with self.assertRaises(ReactAgentError) as ctx:
                await run_react_agent(role_name="critic", instructions="x", task={}, tools=[], final_schema=self.final_schema,
                                      model_config=self.config, max_steps=3)
        self.assertIn("HTTP 503", str(ctx.exception))
        self.assertEqual(len(ctx.exception.trace), 0)

    async def test_missing_model_config_rejected_without_calling_network(self):
        with self.assertRaises(ReactAgentError) as ctx:
            await run_react_agent(role_name="cio", instructions="x", task={}, tools=[], final_schema=self.final_schema, model_config=None)
        self.assertIn("未配置可用的大模型", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
