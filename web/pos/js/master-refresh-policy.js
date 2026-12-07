export function beginMasterRefresh(state){
 if(!state||state.disposed)return false;
 if(state.loading){state.refreshQueued=true;return false;}
 state.loading=true;return true;
}
export function finishMasterRefresh(state){
 if(!state||!state.loading)return false;
 state.loading=false;
 const shouldRefresh=Boolean(state.refreshQueued&&!state.disposed);
 state.refreshQueued=false;
 return shouldRefresh;
}
