'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const source=fs.readFileSync(require('node:path').join(__dirname,'../static/sw.js'),'utf8');
async function click(clients,data={id:'one'},tag='',cache){
 const handlers={};let pending,closed=false;
 vm.runInNewContext(source,{URL,Response,caches:{open:async()=>cache},clients,self:{location:{origin:'https://push.example.com'},addEventListener:(name,fn)=>{handlers[name]=fn}}});
 handlers.notificationclick({notification:{data,tag,close(){closed=true}},waitUntil(task){pending=task}});
 await pending;assert.equal(closed,true);
}
test('existing app is navigated, focused and receives the notification target',async()=>{
 const events=[];const existing={url:'https://push.example.com/?lang=en',async navigate(url){events.push(['navigate',url]);return this},async focus(){events.push(['focus'])},postMessage(notification){events.push(['message',notification.id])}};
 await click({matchAll:async()=>[existing],openWindow(){assert.fail('must reuse existing app')}},{id:'a/b'});
 assert.match(events[0][1],/notification=a%2Fb/);assert.match(events[0][1],/#notification-a%2Fb$/);assert.equal(events[1][0],'focus');assert.deepEqual(events[2],['message','a/b']);
});
test('cold launch opens durable query link and falls back to notification tag',async()=>{
 let target;
 await click({matchAll:async()=>[],openWindow:async url=>{target=url;return null}},{},'tag-id');
 assert.equal(new URL(target).searchParams.get('notification'),'tag-id');
});
test('failed existing-window navigation falls back to a new window',async()=>{
 let opened=false;
 await click({matchAll:async()=>[{url:'https://push.example.com/',navigate:async()=>{throw new Error('unavailable')}}],openWindow:async()=>{opened=true;return null}});
 assert.equal(opened,true);
});

test('click target is persisted before iOS opens the app without returning a client',async()=>{
 let saved;
 const cache={async put(key,response){saved={key,...await response.json()}}};
 await click({matchAll:async()=>[],openWindow:async()=>{
  assert.equal(saved.id,'ios-notification');return null;
 }},{id:'ios-notification'},'',cache);
 assert.equal(saved.key,'/__notification_target');assert.ok(saved.createdAt);
});

test('displaying a push preserves native navigation and browser acknowledgement',async()=>{
 const handlers={};let pending,shown,ack;
 vm.runInNewContext(source,{URL,fetch:async(url,options)=>{ack={url,body:JSON.parse(options.body)}},self:{
  location:{origin:'https://push.example.com'},
  registration:{showNotification:async(title,options)=>{shown={title,...options}}},
  addEventListener:(name,fn)=>{handlers[name]=fn}
 }});
 const navigate='https://push.example.com/?notification=one';
 handlers.push({data:{json:()=>({id:'one',deviceId:'device',receiptSecret:'receipt',notification:{title:'Native',body:'Body',navigate}})},waitUntil(task){pending=task}});
 await pending;
 assert.equal(shown.navigate,navigate);assert.equal(shown.title,'Native');assert.equal(shown.body,'Body');
 assert.equal(shown.data.id,'one');assert.equal(ack.body.notificationId,'one');
});

test('push refreshes app windows and sets the current icon count regardless of visibility',async()=>{
 const handlers={},messages=[],counts=[],requests=[];let pending,shown=0,unread=3;
 const app={url:'https://push.example.com/?lang=en',visibilityState:'hidden',postMessage:data=>messages.push(data.type)};
 const other={url:'https://push.example.com/icon.svg',postMessage:()=>messages.push('wrong window')};
 let windows=[app,other];
 vm.runInNewContext(source,{
  URL,clients:{matchAll:async()=>windows},
  fetch:async(url,options)=>{requests.push([url,options.credentials,options.cache]);return {ok:true,json:async()=>({unread})}},
  self:{location:{origin:'https://push.example.com'},navigator:{setAppBadge:async count=>counts.push(count)},
   registration:{showNotification:async()=>{shown++}},addEventListener:(name,fn)=>{handlers[name]=fn}}
 });
 async function push(){handlers.push({data:{json:()=>({id:'one'})},waitUntil(task){pending=task}});await pending}
 await push();await push();
 app.visibilityState='visible';await push();
 assert.deepEqual(counts,[3,3,3]);assert.equal(requests.length,3);
 windows=[];unread=0;await push();
 assert.deepEqual(counts,[3,3,3,0]);
 assert.deepEqual(requests,Array(4).fill(['/api/me/notifications/unread','same-origin','no-store']));
 assert.equal(shown,4);assert.deepEqual(messages,Array(3).fill('inbox-changed'));
});

test('a parsed WebKit push refreshes the badge and preserves navigation and receipts',async()=>{
 const handlers={},counts=[],shown=[],receipts=[];
 vm.runInNewContext(source,{
  URL,clients:{matchAll:async()=>[]},
  fetch:async(url,options)=>{
   if(url==='/api/me/notifications/unread')return {ok:true,json:async()=>({unread:2})};
   assert.equal(url,'/api/push/ack');
   receipts.push(JSON.parse(options.body));
   return {ok:true};
  },
  self:{location:{origin:'https://push.example.com'},navigator:{setAppBadge:async count=>counts.push(count)},
   registration:{showNotification:async(title,options)=>shown.push([title,options.navigate,options.data.id])},
   addEventListener:(name,fn)=>{handlers[name]=fn}}
 });
 let pending;
 const navigate='https://push.example.com/?notification=one';
 handlers.push({data:null,appBadge:4,notification:{title:'Hello',body:'Message',navigate,tag:'one',
  data:{id:'one',deviceId:'device',receiptSecret:'receipt'}},waitUntil(task){pending=task}});
 await pending;
 assert.deepEqual(counts,[2]);
 assert.deepEqual(shown,[['Hello',navigate,'one']]);
 assert.deepEqual(receipts,[{notificationId:'one',deviceId:'device',receiptSecret:'receipt'}]);
});

test('a delayed worker response yields to a newer push',async()=>{
 const handlers={},counts=[],responses=[];
 vm.runInNewContext(source,{
  URL,clients:{matchAll:async()=>[]},fetch:()=>new Promise(resolve=>responses.push(resolve)),
  self:{location:{origin:'https://push.example.com'},navigator:{setAppBadge:async count=>counts.push(count)},
   registration:{showNotification:async()=>{}},addEventListener:(name,fn)=>{handlers[name]=fn}}
 });
 function push(){let pending;handlers.push({waitUntil(task){pending=task}});return pending}
 const flush=()=>new Promise(resolve=>setImmediate(resolve));
 const response=unread=>({ok:true,json:async()=>({unread})});
 const first=push(),second=push();await flush();
 responses[1](response(2));await second;
 responses[0](response(1));await first;
 assert.deepEqual(counts,[2]);
});

test('badge refresh survives a display failure and holds the push event open',async()=>{
 const handlers={},counts=[],messages=[];let pending,resolveFetch;
 vm.runInNewContext(source,{
  URL,clients:{matchAll:async()=>[{url:'https://push.example.com/',postMessage:data=>messages.push(data.type)}]},
  fetch:url=>{assert.equal(url,'/api/me/notifications/unread');return new Promise(resolve=>{resolveFetch=resolve})},
  self:{location:{origin:'https://push.example.com'},navigator:{setAppBadge:async count=>counts.push(count)},
   registration:{showNotification:async()=>{throw Error('display failed')}},addEventListener:(name,fn)=>{handlers[name]=fn}}
 });
 handlers.push({data:{json:()=>({id:'one',deviceId:'device',receiptSecret:'receipt',app_badge:7})},waitUntil(task){pending=task}});
 assert.equal(typeof resolveFetch,'function');
 let finished=false;
 const rejected=assert.rejects(pending,/display failed/).then(()=>{finished=true});
 await new Promise(resolve=>setImmediate(resolve));
 assert.equal(finished,false);
 resolveFetch({ok:true,json:async()=>({unread:4})});
 await rejected;
 assert.deepEqual(counts,[4]);assert.deepEqual(messages,['inbox-changed']);
});

test('worker falls back to a valid push badge and clears on unauthorized responses',async()=>{
 const handlers={},counts=[];let pending,fetchUnread;
 vm.runInNewContext(source,{
  URL,clients:{matchAll:async()=>[]},fetch:()=>fetchUnread(),
  self:{location:{origin:'https://push.example.com'},navigator:{setAppBadge:async count=>counts.push(count)},
   registration:{showNotification:async()=>{}},addEventListener:(name,fn)=>{handlers[name]=fn}}
 });
 async function push(payload,fetcher){
  fetchUnread=fetcher;
  handlers.push({data:{json:()=>payload},waitUntil(task){pending=task}});
  await pending;
 }
 const offline=async()=>{throw Error('offline')};
 const unavailable=async()=>({ok:false,status:503});
 await push({app_badge:6},offline);
 await push({app_badge:0},unavailable);
 for(const invalid of [-1,1.2,'8',null,Number.MAX_SAFE_INTEGER+1]){
  await push({app_badge:invalid},offline);
 }
 await push({id:'legacy'},unavailable);
 await push({app_badge:9},async()=>({ok:false,status:401}));
 assert.deepEqual(counts,[6,0,0]);
});

test('iOS window that refuses navigation still receives the target and is focused',async()=>{
 const events=[];
 await click({matchAll:async()=>[{
  url:'https://push.example.com/',navigate:async()=>{throw new Error('inert launch client')},
  postMessage:notification=>events.push(['message',notification.id]),focus:async()=>events.push(['focus'])
 }],openWindow:async()=>assert.fail('reuse the installed app')},{id:'ios-notification'});
 assert.deepEqual(events,[['message','ios-notification'],['focus']]);
});
test('null navigation result can still reuse a surviving app window',async()=>{
 let focused=false,notification;
 await click({matchAll:async()=>[{
  url:'https://push.example.com/',navigate:async()=>null,
  postMessage:data=>{notification=data},focus:async()=>{focused=true}
 }],openWindow:async()=>assert.fail('reuse the surviving client')});
 assert.equal(focused,true);assert.equal(notification.id,'one');
});
test('cache errors and disappearing clients do not prevent opening the notification URL',async()=>{
 let target;
 await click({matchAll:async()=>[{
  url:'https://push.example.com/',navigate:async()=>{throw Error('gone')},
  postMessage(){throw Error('gone')}
 }],openWindow:async url=>{target=url;return null}}, {id:'one'},'',{put:async()=>{throw Error('storage blocked')}});
 assert.equal(new URL(target).searchParams.get('notification'),'one');
});

test('failed receipt is persisted and rechecked without displaying another notification',async()=>{
 const handlers={},stored=new Map();let pending,requests=0,shown=0,done=false;
 const cache={put:async(key,value)=>stored.set(key,value),delete:async key=>stored.delete(key),keys:async()=>[...stored.keys()],match:async key=>stored.get(key).clone()};
 vm.runInNewContext(source,{URL,Response,caches:{open:async()=>cache},fetch:async()=>({ok:++requests>1,status:503}),self:{
  location:{origin:'https://push.example.com'},registration:{showNotification:async()=>{shown++}},
  addEventListener:(name,fn)=>{handlers[name]=fn}
 }});
 handlers.push({data:{json:()=>({id:'one',deviceId:'device',receiptSecret:'receipt'})},waitUntil(task){pending=task}});
 await pending;assert.equal(stored.size,1);assert.equal(shown,1);
 handlers.message({data:{type:'retry-push-receipts'},ports:[{postMessage(){done=true}}],waitUntil(task){pending=task}});
 await pending;assert.equal(stored.size,0);assert.equal(requests,2);assert.equal(shown,1);assert.equal(done,true);
});
