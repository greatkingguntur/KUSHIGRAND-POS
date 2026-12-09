import test from "node:test";
import assert from "node:assert/strict";
import { beginMasterRefresh, finishMasterRefresh } from "../js/master-refresh-policy.js";
test("coalesces updates that arrive during an active master refresh",()=>{const state={loading:false,disposed:false,refreshQueued:false};assert.equal(beginMasterRefresh(state),true);assert.equal(beginMasterRefresh(state),false);assert.equal(state.refreshQueued,true);assert.equal(finishMasterRefresh(state),true);assert.equal(state.loading,false);assert.equal(state.refreshQueued,false);});
test("does not queue refreshes after workspace disposal",()=>{const state={loading:false,disposed:true,refreshQueued:false};assert.equal(beginMasterRefresh(state),false);assert.equal(finishMasterRefresh(state),false);});
test("ignores duplicate completion calls when no refresh is active",()=>{const state={loading:false,disposed:false,refreshQueued:true};assert.equal(finishMasterRefresh(state),false);assert.equal(state.refreshQueued,true);});
