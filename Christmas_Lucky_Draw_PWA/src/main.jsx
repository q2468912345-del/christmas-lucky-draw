import React,{useEffect,useState} from 'react';
import {createRoot} from 'react-dom/client';
import {createClient} from '@supabase/supabase-js';
import {Gift,Snowflake,Users,LockKeyhole,Copy,LogOut,CheckCircle2,Gamepad2,RefreshCw,Eye,EyeOff} from 'lucide-react';
import './style.css';

const URL=import.meta.env.VITE_SUPABASE_URL,KEY=import.meta.env.VITE_SUPABASE_ANON_KEY;
const supabase=URL&&KEY?createClient(URL,KEY):null;
const ID_KEY='christmas_draw_participant_id',STATE_KEY='christmas_draw_registration';
const getPid=()=>{let id=localStorage.getItem(ID_KEY);if(!id){id=crypto.randomUUID();localStorage.setItem(ID_KEY,id)}return id};
const pid=getPid();
const saved=()=>{try{return JSON.parse(localStorage.getItem(STATE_KEY)||'null')}catch{return null}};

function MobileTestPage(){
 const [name,setName]=useState(''),[gift,setGift]=useState('');
 const [status,setStatus]=useState(null),[busy,setBusy]=useState(false),[notice,setNotice]=useState('');
 const clientId=getPid();
 const call=async(fn,args={})=>{const {data,error}=await supabase.rpc(fn,args);if(error)throw error;return data};
 const refresh=async()=>{try{const d=await call('test_mobile_status',{p_client_id:clientId});setStatus(d)}catch(e){setNotice(e.message||String(e))}};
 useEffect(()=>{if(!supabase)return;refresh();const t=setInterval(refresh,2000);return()=>clearInterval(t)},[]);
 const register=async e=>{e.preventDefault();setBusy(true);setNotice('');try{await call('test_mobile_register',{p_client_id:clientId,p_name:name.trim(),p_gift:gift.trim()});await refresh();setNotice('手機測試登記完成')}catch(e){setNotice(e.message||String(e))}finally{setBusy(false)}};
 const click=async()=>{setBusy(true);setNotice('');try{const n=await call('test_mobile_click',{p_client_id:clientId});await refresh();setNotice('點擊已記錄：'+n+' 次')}catch(e){setNotice(e.message||String(e))}finally{setBusy(false)}};
 const p=status?.participant;
 return <main className="shell">
  <header><div className="brand">CHRISTMAS ✦ 2026</div><h1>手機實測專區</h1><p>13 位虛擬測試者＋1 位手機實測者</p><div className="ornament">🎄　📱　🎁　❄️</div></header>
  {!supabase?<section className="panel">Supabase 尚未設定。</section>:!status?.registered?
   <form className="panel" onSubmit={register}>
    <div className="section-title"><Gift/><h2>加入手機測試名額</h2></div>
    <p className="hint">{status?.started?'測試場次已建立，請填寫姓名與禮物。':'請先由管理員在後台建立 13 位虛擬測試者，再回到此頁登記。'}</p>
    <label>姓名</label><input value={name} onChange={e=>setName(e.target.value)} required maxLength="40" placeholder="輸入手機測試者姓名"/>
    <label>準備的禮物</label><input value={gift} onChange={e=>setGift(e.target.value)} required maxLength="100" placeholder="輸入禮物名稱"/>
    <button className="primary" disabled={busy||!status?.started}>加入唯一手機名額</button>
    <button type="button" className="ghost" onClick={refresh}>重新檢查名額</button>
   </form>
   :<section className="panel result">
    <div>MOBILE TEST CONNECTED</div><h2>{p?.display_name}，手機已連線</h2>
    <p>你的禮物：{p?.submitted_gift}</p>
    <p>目前點擊次數：<b>{p?.click_count??0}</b></p>
    {status?.game_started?<button className="primary" onClick={click} disabled={busy}><Gamepad2/> 點擊參加小遊戲</button>:<p className="hint">{status?.completed?'測試抽籤已完成。':'等待管理員開始小遊戲。開始後即可用手機點擊。'}</p>}
    {p?.ranking!=null&&<p>小遊戲排名：第 {p.ranking} 名</p>}
    {p?.drawn_gift_number!=null&&<div><p>你抽中的禮物編號</p><div className="big-number">{String(p.drawn_gift_number).padStart(2,'0')}</div></div>}
    <button className="ghost" onClick={refresh}>重新整理狀態</button>
   </section>}
  {notice&&<div className="notice" role="status">{notice}<button onClick={()=>setNotice('')}>×</button></div>}
  <p className="fine">此頁只連接虛擬測試資料，不會建立正式活動登記。</p>
 </main>;
}

function App(){
 const [name,setName]=useState(''),[gift,setGift]=useState(''),[mine,setMine]=useState(saved());
 const [showOwnGift,setShowOwnGift]=useState(true);
 const [password,setPassword]=useState(''),[admin,setAdmin]=useState(false),[adminOpen,setAdminOpen]=useState(false);
 const [rows,setRows]=useState([]),[notice,setNotice]=useState(''),[busy,setBusy]=useState(false),[clicks,setClicks]=useState(0);
 const [testRows,setTestRows]=useState([]),[testMode,setTestMode]=useState(false),[testResult,setTestResult]=useState(null),[testGameStarted,setTestGameStarted]=useState(false);
 const [coupleA,setCoupleA]=useState(''),[coupleB,setCoupleB]=useState(''),[couplePairs,setCouplePairs]=useState([]);
 const [testCoupleA,setTestCoupleA]=useState(''),[testCoupleB,setTestCoupleB]=useState(''),[testCouplePairs,setTestCouplePairs]=useState([]);
 const [drawStatus,setDrawStatus]=useState(null),[phase,setPhase]=useState(null);
 const call=async(fn,args={})=>{const {data,error}=await supabase.rpc(fn,args);if(error)throw error;return data};
 const refresh=async()=>{if(!supabase)return;try{if(admin){const r=await call('admin_ranking',{p_password:password});setRows(r||[]);const cp=await call('admin_list_couples',{p_password:password});setCouplePairs((cp||[]).map(x=>({participant_a:x.participant_a,participant_b:x.participant_b})))} }catch(e){setNotice(e.message)}};
 useEffect(()=>{if(admin)refresh()},[admin]);
 useEffect(()=>{if(!supabase)return;let live=true;const poll=async()=>{try{const d=await call('public_draw_phase');if(live)setPhase(d)}catch{}};poll();const timer=setInterval(poll,1000);return()=>{live=false;clearInterval(timer)}},[]);
 useEffect(()=>{if(!mine||mine.result||!supabase)return;let live=true;const poll=async()=>{try{const d=await call('my_draw_status',{p_participant_id:pid});if(live)setDrawStatus(d)}catch{}};poll();const timer=setInterval(poll,3000);return()=>{live=false;clearInterval(timer)}},[mine?.id,mine?.result]);
 const act=async fn=>{setBusy(true);setNotice('');try{await fn()}catch(e){setNotice(e.message||String(e))}finally{setBusy(false)}};
 async function register(e){e.preventDefault();await act(async()=>{const d=await call('draw_number',{p_name:name.trim(),p_participant_id:pid,p_submitted_gift:gift.trim()});const x={id:pid,name:d.name||name.trim(),gift:d.gift||gift.trim()};localStorage.setItem(STATE_KEY,JSON.stringify(x));setMine(x);setNotice('登記完成。尚未分配抽籤號碼。')})}
 async function clickGame(){await act(async()=>{const n=await call('submit_game_click',{p_participant_id:pid});setClicks(Number(n));setNotice('點擊已記錄：'+n+' 次')})}
 async function drawGift(){await act(async()=>{const d=await call('draw_next',{p_participant_id:pid});setMine({...mine,result:d.gift_number,giftName:d.gift_name});localStorage.setItem(STATE_KEY,JSON.stringify({...mine,result:d.gift_number,giftName:d.gift_name}));setNotice('抽籤完成')})}
 async function login(){await act(async()=>{const ok=await call('admin_check',{p_password:password});if(!ok)throw Error('管理員密碼錯誤');setAdmin(true);setNotice('管理員登入成功')})}
 async function adminAction(fn,args={}){await act(async()=>{await call(fn,{p_password:password,...args});await refresh();setNotice('操作完成')})}
 async function beginTestGame(){await act(async()=>{await call('admin_test_begin_game',{p_password:password});const d=await call('admin_test_snapshot',{p_password:password});setTestRows(d.participants||[]);setTestGameStarted(true);setTestResult(null);setNotice('虛擬小遊戲已開始，現在可模擬點擊')})}
 async function addTestClick(id){await act(async()=>{const p=testRows.find(x=>x.id===id);await call('admin_test_set_clicks',{p_password:password,p_participant_id:id,p_click_count:Number(p?.click_count||0)+1});setTestRows(old=>old.map(x=>x.id===id?{...x,click_count:Number(x.click_count||0)+1}:x))})}
 async function closeTestGame(){await act(async()=>{await call('admin_test_close_game',{p_password:password});const d=await call('admin_test_snapshot',{p_password:password});setTestRows(d.participants||[]);setTestGameStarted(false);setNotice('虛擬小遊戲結束，已依點擊次數產生排名')})}
 async function saveTestCouples(){await act(async()=>{const pairs=[...testCouplePairs];if(testCoupleA&&testCoupleB){if(testCoupleA===testCoupleB)throw Error('不可選擇同一位虛擬參加者');pairs.push({participant_a:testCoupleA,participant_b:testCoupleB})}await call('admin_test_set_couples',{p_password:password,p_pairs:pairs});setTestCouplePairs(pairs);setTestCoupleA('');setTestCoupleB('');setNotice('虛擬情侶配對已儲存')})}
 async function saveCouples(){await act(async()=>{const pairs=[...couplePairs];if(coupleA&&coupleB){if(coupleA===coupleB)throw Error('不可選擇同一人');pairs.push({participant_a:coupleA,participant_b:coupleB})}await call('admin_set_couples',{p_password:password,p_pairs:pairs});setCouplePairs(pairs);setCoupleA('');setCoupleB('');setNotice('情侶配對已儲存；小遊戲開始後會鎖定')})}
 function removeCouple(i){setCouplePairs(p=>p.filter((_,n)=>n!==i))}
 async function loadTest(){await act(async()=>{await call('admin_test_start',{p_password:password});const d=await call('admin_test_snapshot',{p_password:password});setTestRows(d.participants||[]);setTestCouplePairs(d.couples||[]);setTestGameStarted(!!d.game_started);setTestMode(true);setNotice('已建立獨立虛擬測試資料')})}
 async function runTestDraw(){await act(async()=>{const result=await call('admin_test_run_draw',{p_password:password});setTestResult(result);const snap=await call('admin_test_snapshot',{p_password:password});setTestRows(snap.participants||[]);setTestCouplePairs(snap.couples||[]);setTestGameStarted(!!snap.game_started);setNotice('抽籤測試完成：13 位虛擬測試者＋1 位手機實測者，共 14 人、14 份不同禮物，未抽到本人或伴侶')})}
 async function resetTest(){await act(async()=>{await call('admin_reset_test_mode',{p_password:password});setTestRows([]);setTestCouplePairs([]);setTestGameStarted(false);setTestMode(false);setTestResult(null);setNotice('測試資料已清除；正式資料不受影響')})}
 async function copy(){await navigator.clipboard.writeText(location.href);setNotice('活動連結已複製')}
 if(window.location.hash==='#test')return <MobileTestPage/>;
 return <main className="shell">
 <header><div className="snow"><Snowflake/><Snowflake/><Snowflake/></div><div className="brand">CHRISTMAS ✦ 2026</div><h1>聖誕幸運抽籤</h1><p>登記・小遊戲・依排名逐人抽籤</p><div className="ornament">🎄　🎁　❄️　🎅　❄️　🎁</div></header>
 {!supabase?<section className="panel">Supabase 尚未設定。</section>:<>
 {!mine?<form className="panel" onSubmit={register}><div className="section-title"><Gift/><h2>登記姓名與準備的禮物</h2></div><label>姓名</label><input value={name} onChange={e=>setName(e.target.value)} required maxLength="40" placeholder="請輸入姓名"/><label>你準備的禮物</label><input value={gift} onChange={e=>setGift(e.target.value)} required maxLength="100" placeholder="請輸入禮物名稱"/><button className="primary" disabled={busy}>完成登記（不抽號碼）</button><p className="hint">登記完成不會分配號碼，也不會公開參加者清單。</p></form>:<section className="panel result"><div>REGISTRATION COMPLETE</div><h2>{mine.name}，已完成登記</h2><p className="own-gift">你的禮物：<span>{showOwnGift?mine.gift:'••••••'}</span><button type="button" className="gift-visibility" onClick={()=>setShowOwnGift(v=>!v)} aria-label={showOwnGift?'隱藏禮物':'顯示禮物'} title={showOwnGift?'隱藏禮物':'顯示禮物'}>{showOwnGift?<Eye size={19}/>:<EyeOff size={19}/>}</button></p>{mine.result?<div className="big-number">{String(mine.result).padStart(2,'0')}</div>:phase?.game_started&&!phase?.game_closed&&phase?.seconds_left>0?<><div className="big-number">{phase.seconds_left}</div><p>小遊戲進行中，剩餘秒數</p><button className="primary" onClick={clickGame} disabled={busy}><Gamepad2/> 點擊累計（目前 {clicks} 次）</button></> :null}{!mine.result&&drawStatus?.can_draw&&<button className="primary" onClick={drawGift} disabled={busy}>輪到我了，抽取禮物</button>}{!mine.result&&!drawStatus?.can_draw&&<p className="hint">{drawStatus?.my_rank?`你的順位：${drawStatus.my_rank}，請等待前一位完成抽籤。` :''}</p>}{mine.result&&<p>抽中：{mine.giftName||('第 '+mine.result+' 號')}</p>}</section>}
 </>}
 <footer><button className="ghost" onClick={copy}><Copy size={16}/> 複製活動連結</button><button className="ghost" onClick={()=>setAdminOpen(v=>!v)}><LockKeyhole size={16}/> 管理員模式</button></footer>
 {adminOpen&&<section className="panel admin"><div className="section-title"><LockKeyhole/><h2>管理員後台</h2></div>{!admin?<><label>管理員密碼</label><input type="password" value={password} onChange={e=>setPassword(e.target.value)} placeholder="輸入管理員密碼"/><button className="primary" onClick={login} disabled={busy}>登入</button></>:<>
 <div className="reset-box virtual-test-panel"><h3>🧪 13 位虛擬測試者＋1 個手機名額</h3><p className="hint">正式活動資料完全隔離。先建立 13 位虛擬測試者，再用手機開啟下方測試連結登記第 14 位。</p><button className="primary" onClick={loadTest} disabled={busy}>① 建立 13 位虛擬測試者＋手機名額</button><p className="hint">手機測試網址：{window.location.origin+window.location.pathname}#test</p><button className="ghost" onClick={async()=>{await navigator.clipboard.writeText(window.location.origin+window.location.pathname+'#test');setNotice('手機測試網址已複製')}}>複製手機測試網址</button><button className="ghost" onClick={async()=>{const d=await call('admin_test_snapshot',{p_password:password});setTestRows(d.participants||[]);setTestCouplePairs(d.couples||[]);setTestGameStarted(!!d.game_started);setNotice('已更新手機連線狀態')}} disabled={busy||!testMode}>更新手機連線狀態</button>{testMode&&<div className="reset-box"><h3>② 設定虛擬情侶配對（最多 7 對）</h3><p className="hint">只套用於 13 位虛擬測試者＋1 位手機實測者，不會修改正式情侶配對。先建立虛擬測試者，再設定配對；最多 7 對。初始不預設任何配對，避免可選名單被占用。</p><div className="admin-list">{testCouplePairs.map((p,i)=><div className="admin-person" key={i}><b>{testRows.find(x=>x.id===p.participant_a)?.display_name||p.participant_a} ❤️ {testRows.find(x=>x.id===p.participant_b)?.display_name||p.participant_b}</b><button className="danger" onClick={()=>setTestCouplePairs(v=>v.filter((_,n)=>n!==i))} disabled={busy}>移除此配對</button></div>)}</div><label>虛擬配對 A</label><select value={testCoupleA} onChange={e=>setTestCoupleA(e.target.value)}><option value="">選擇虛擬人物</option>{testRows.filter(p=>!testCouplePairs.some(c=>c.participant_a===p.id||c.participant_b===p.id)&&p.id!==testCoupleB).map(p=><option key={p.id} value={p.id}>{p.display_name}</option>)}</select><label>虛擬配對 B</label><select value={testCoupleB} onChange={e=>setTestCoupleB(e.target.value)}><option value="">選擇虛擬人物</option>{testRows.filter(p=>!testCouplePairs.some(c=>c.participant_a===p.id||c.participant_b===p.id)&&p.id!==testCoupleA).map(p=><option key={p.id} value={p.id}>{p.display_name}</option>)}</select><button className="primary" onClick={saveTestCouples} disabled={busy||!testCoupleA||!testCoupleB||testCouplePairs.length>=7}>儲存虛擬配對</button><button className="ghost" onClick={saveTestCouples} disabled={busy}>套用目前虛擬配對</button></div>}<button className="primary" onClick={beginTestGame} disabled={busy||!testMode||testGameStarted||!testRows.some(p=>p.is_mobile)}>③ 開始小遊戲（13 位虛擬＋手機）</button><button className="primary" onClick={closeTestGame} disabled={busy||!testGameStarted}>④ 結束小遊戲並產生排名</button><button className="primary" onClick={runTestDraw} disabled={busy||!testMode||testGameStarted||testRows.some(p=>p.ranking==null)}>⑤ 執行 13＋1 人完整抽籤測試</button><button className="danger" onClick={resetTest} disabled={busy}>⑥ 重置虛擬測試資料</button>{testResult&&<p className="hint">測試結果：{testResult.draw_count}/14 人完成｜不同禮物 {testResult.unique_gifts}/14｜本人／伴侶違規 {testResult.invalid_self_or_partner}</p>}{testMode&&<div className="admin-list">{testRows.map(p=><div className="admin-person" key={p.id}><b>{p.display_name}{p.is_mobile?'（手機實測）':''}</b><span>{p.submitted_gift}</span>{testGameStarted?<><small>點擊 {p.click_count||0} 次</small><button className="ghost" onClick={()=>addTestClick(p.id)} disabled={busy}>＋ 模擬點擊一次</button></>:p.ranking!=null?<small>點擊 {p.click_count||0} 次｜排名 {p.ranking}</small>:<small>尚未開始小遊戲</small>}</div>)}</div>}</div><p className="hint">管理流程：登記完成 → 開啟小遊戲 → 結束遊戲 → 調整排名 → 確認排名 → 逐人抽籤 → 全部完成後開放投票。</p>
 <div className="reset-box"><h3>情侶配對設定（最多 7 對）</h3><p className="hint">配對只供抽籤排除本人及伴侶禮物使用；小遊戲開始後鎖定。</p><div className="admin-list">{couplePairs.map((p,i)=><div className="admin-person" key={i}><b>{rows.find(x=>x.participant_id===p.participant_a)?.display_name||p.participant_a} ❤️ {rows.find(x=>x.participant_id===p.participant_b)?.display_name||p.participant_b}</b><button className="danger" onClick={()=>removeCouple(i)} disabled={busy}>移除此配對</button></div>)}</div><label>配對 A</label><select value={coupleA} onChange={e=>setCoupleA(e.target.value)}><option value="">選擇參加者</option>{rows.map(p=><option key={p.participant_id} value={p.participant_id}>{p.display_name}</option>)}</select><label>配對 B</label><select value={coupleB} onChange={e=>setCoupleB(e.target.value)}><option value="">選擇參加者</option>{rows.map(p=><option key={p.participant_id} value={p.participant_id}>{p.display_name}</option>)}</select><button className="primary" onClick={saveCouples} disabled={busy||!coupleA||!coupleB}>儲存情侶配對</button><button className="ghost" onClick={saveCouples} disabled={busy}>套用目前配對設定</button></div><button className="primary" onClick={()=>adminAction('admin_start_game')} disabled={busy}>全數登記完畢，開啟小遊戲</button>
 <button className="primary" onClick={()=>adminAction('admin_close_game')} disabled={busy}>結束小遊戲</button>
 <button className="ghost" onClick={refresh} disabled={busy}><RefreshCw size={15}/> 重新讀取排名</button>
 <div className="admin-list">{rows.map((r,i)=><div className="admin-person" key={r.participant_id}><b>{r.display_name}｜{r.click_count} 次</b><label>排名（可手動調整）</label><input type="number" min="1" max="14" defaultValue={r.ranking||i+1} onBlur={e=>adminAction('admin_set_ranking',{p_participant_id:r.participant_id,p_ranking:Number(e.target.value)})}/></div>)}</div>
 <button className="primary" onClick={()=>adminAction('admin_confirm_ranking')} disabled={busy}>確認排名並建立抽籤順序</button>
 <button className="primary" onClick={()=>adminAction('admin_open_voting')} disabled={busy}>全部抽完後開放投票</button>
 
 <button className="ghost" onClick={()=>{setAdmin(false);setPassword('')}}><LogOut size={16}/> 登出</button>
 </>}</section>}
 {notice&&<div className="notice" role="status">{notice}<button onClick={()=>setNotice('')}>×</button></div>}
 <p className="fine">Made with 🎄 for a joyful Christmas</p></main>;
}
createRoot(document.getElementById('root')).render(<App/>);
