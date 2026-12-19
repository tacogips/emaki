#+feature dynamic-literals
package shared_camera

import "core:os"
import "core:fmt"
import q "../../vendor/raven/quint-odin"

State :: struct {
	pan: [2]f64, // application convention, logical units
	ticks: int, // percent
}

Step :: proc(s:^State, cursor:[2]f64, request:int) -> (position:[2]f64, ok:bool)

Runner :: struct {
	initial: State,
	current: State,
	fields: [3]string,
	step: Step,
}

start :: proc(r:^Runner, row:q.Row) -> bool {
	r.current = r.initial
	return true
}

apply :: proc(r:^Runner, row:q.Row) -> bool {
	request,ok := q.integer(row["request"])
	x,a := q.integer(row["sx"])
	y,b := q.integer(row["sy"])
	if !ok || !a || !b || request <= 0 || request > 400000 {return false}
	cursor := [2]f64{f64(x),f64(y)}
	position,valid := r.step(&r.current,cursor,int(request))
	if !valid || r.current.ticks <= 0 {return false}
	// An independent grip invariant: the projected distance equals
	// pointer displacement for both coordinate conventions.
	delta := cursor - [2]f64{90,110}
	actual := (position-[2]f64{80,100})*(f64(r.current.ticks)/100)
	return abs(actual.x-delta.x) <= 1e-8 && abs(actual.y-delta.y) <= 1e-8
}

matches :: proc(r:^Runner, row:q.Row) -> bool {
	for key,i in r.fields {
		value,valid := q.integer(row[key])
		if !valid {return false}
		if i == 2 {return value == i64(r.current.ticks)}
		if !(abs(r.current.pan[i]*100-f64(value)) <= 1e-6) {return false}
	}
	return false
}

run :: proc(name:string, initial:State, fields:[3]string, step:Step) {
	if len(os.args) < 2 {os.exit(2)}
	model := q.Model(Runner){selector="op",matches=matches,actions={"init"=start,"zoom"=apply}}
	defer delete(model.actions)
	for path in os.args[1:] {
		r := Runner{initial,initial,fields,step}
		defer free_all(context.temp_allocator)
		if !q.replay(model,&r,path) {os.exit(1)}
	}
	fmt.println(name,"zoom and drag matched",len(os.args)-1,"histories")
}
