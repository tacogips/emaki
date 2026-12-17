package main

import "core:fmt"
import d "../../decisions"

main :: proc() {
	for duration in ([6]u64{0,1,999999,1000000,1<<32,max(u64)}) {
		for units in ([8]u32{0,1,499999,500000,999999,1000000,1000001,max(u32)}) {
			fmt.println("seek",duration,units,d.seek_ms(duration,units))
		}
	}
	flags := [2]bool{false,true}
	for a in flags {
		for b in flags {
			for c in flags {
				for e in flags {fmt.println("publish",a,b,c,e,d.publishable(a,b,c,e))}
			}
		}
	}
	K :: 1 << 52
	edges := [10]i64{-K-1,-K,-1,0,1,2,16383,16384,K,K+1}
	clips := [9][3]i64{{0,1,1},{1,1,1},{1,2,16384},{0,16384,16384},
	                    {-1,1,1},{0,2,1},{1,0,1},{0,0,0},{0,1,16385}}
	for lo in edges {
		for hi in edges {
			for clip in clips {
				r,status := d.region_axis(lo,hi,clip.x,clip.y,clip.z)
				fmt.println("axis",lo,hi,clip.x,clip.y,clip.z,status,r.origin,r.extent,r.clip_origin,r.clip_extent)
			}
		}
	}
}
