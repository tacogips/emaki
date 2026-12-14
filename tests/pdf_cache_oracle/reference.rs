#![allow(dead_code)]
include!("policy.rs");
use std::io::{self,Write};
use std::sync::atomic::{AtomicBool,Ordering};
#[derive(Clone,Default)]
pub struct CancelToken(Arc<AtomicBool>);
impl CancelToken {
    fn cancel(&self) {self.0.store(true,Ordering::Relaxed);}
}
pub struct RenderImage(usize,u64);

fn main() {
    let mut out=io::BufWriter::new(io::stdout().lock());
    macro_rules! put { ($($x:expr),*) => { $(out.write_all(&($x as u64).to_le_bytes()).unwrap();)* } }
    let keys:Vec<_>=(0..12).map(|i|CacheKey{
        source_id:if i<8 {1}else{2}, page:(i%8)/2, width_px:if i%3==0 {96}else{1024},
        lod:if i%2==0 {Lod::Page}else{Lod::Thumbnail}
    }).collect();
    let idx=|k|keys.iter().position(|x|*x==k).unwrap();
    let mut seed=0x8f54b120u32;
    let mut rand=||{seed^=seed<<13; seed^=seed>>17; seed^=seed<<5; seed as usize};
    for round in 0..64 {
        let config=CacheConfig{max_entries:round%5+1,max_bytes:(round%7+1) as u64*16};
        put!(config.max_entries,config.max_bytes);
        let mut c=CacheCore::new(config);
        let mut users=[c.register_consumer(1),c.register_consumer(1),c.register_consumer(2)];
        let mut tokens=vec![];
        for step in 0..128 {
            let u=rand()%3;
            let op=if step<3 {0} else if step==3 {1} else {rand()%13};
            let mut j=rand()%keys.len();
            if (2..=5).contains(&op) {
                let pending:Vec<_>=(0..keys.len()).filter(|&p|c.jobs.contains_key(&keys[p])).collect();
                if !pending.is_empty() {j=pending[rand()%pending.len()];}
            } else if op==6 || op==7 {
                let live:Vec<_>=(0..keys.len()).filter(|&p|c.entries.contains_key(&keys[p])).collect();
                if !live.is_empty() {j=live[rand()%live.len()];}
            }
            let k=keys[j];
            let id=users[u];
            put!(op,u,j);
            match op {
                0|10|11=>{
                    let mask=rand()%4096;
                    let mut demand:Vec<_>=keys.iter().enumerate().filter(|(i,_)|mask&(1<<i)!=0).map(|(_,k)|*k).collect();
                    if let Some(first)=demand.first(){demand.push(*first);}
                    put!(mask);
                    c.set_demand(id,&demand);
                }
                1|12=>{
                    let jobs=c.jobs_to_start();
                    put!(jobs.len());
                    for (key,token,g) in jobs {put!(idx(key),g);tokens.push(token);}
                }
                2..=5=>{
                    let g=c.jobs.get(&k).map_or(0,|job|job.generation);
                    let g=if op==5 {g.wrapping_add(1)}else{g};
                    put!(g);
                    if op==4 {c.fail(k,g);} else {
                        let bytes=((rand()%13)+1) as u64*4;
                        let result=c.complete(k,g,Arc::new(RenderImage(j,g)),bytes);
                        put!(bytes,result);
                    }
                }
                6=>{let r=match c.get(k){CacheLookup::Ready(_)=>0,CacheLookup::Pending=>1,
                    CacheLookup::Deferred=>2,CacheLookup::Missing=>3};put!(r);}
                7=>c.mark_painted(k),
                8=>{let show=rand()%2==0;put!(show);c.set_visible(id,show);}
                9=>{c.release_consumer(id); users[u]=c.register_consumer(if u<2 {1}else{2});}
                _=>unreachable!()
            }
            let demand=c.union();
            put!(c.live_entries(),c.live_bytes(),c.deferred.len(),c.drops.len());
            for key in &keys {
                put!(demand.contains(key));
                if let Some(e)=c.entries.get(key){put!(0,e.image.1,e.age,e.bytes,e.painted);}
                else if let Some(job)=c.jobs.get(key){put!(1,job.generation,job.age);}
                else if c.deferred.contains(key){put!(2);} else {put!(3);}
            }
            for t in &tokens {put!(t.0.load(Ordering::Relaxed));}
            let mut drops=c.take_pending_drops();
            if op==9 {drops.sort_by_key(|d|d.0.0);}
            for (image,reason) in drops {put!(image.0,image.1,reason);}
        }
    }
    out.flush().unwrap();
}
