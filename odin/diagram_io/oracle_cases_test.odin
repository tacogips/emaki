// Oracle table for odin/diagram_io: regenerate with "$(raven home --create)/diagram-io-oracle" (see implementation.md).
// The checked-in values below were derived by hand from the Rust sources (jsonl.rs, model.rs,
// serde_json rules); they have NOT been produced by running the baseline.
#+test
package emaki_diagram_io

ORACLE_CASES := [?]Oracle_Case {
	{
		name = "01-rust-round-trip",
		input = `{"k":"doc","v":1,"id":"d","title":"Test","libraries":[],"future":{"a":1}}` + "\n" + `{"k":"el","id":"a","shape":"rect","x":-0.0,"y":12.50,"w":10,"h":20,"z":"a","future":{"nested":[1,2]}}` + "\n" + `{"k":"future","data":{"x":1}}` + "\n",
		ok = true,
		output = `{"k":"doc","v":1,"id":"d","title":"Test","libraries":[],"future":{"a":1}}` + "\n" + `{"k":"scene","id":"main","name":"Main"}` + "\n" + `{"k":"el","id":"a","shape":"rect","x":0,"y":12.5,"w":10,"h":20,"z":"a","future":{"nested":[1,2]}}` + "\n" + `{"k":"future","data":{"x":1}}` + "\n",
		reload_ok = true,
	},
	{
		name = "02-endpoint-mixed",
		input = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n" + `{"k":"conn","id":"c","from":{"pt":[1,2],"el":"a","port":"p"},"to":{"pt":[0,0]},"z":"a"}` + "\n",
		ok = false,
		line = 2,
		has_field = false,
		field = "",
		message = "free endpoint cannot contain attachment fields",
	},
	{
		name = "03-dup-doc-before-schema",
		input = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n" + `{"k":"el","id":"a"}` + "\n" + `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n",
		ok = false,
		line = 3,
		has_field = true,
		field = "k",
		message = "duplicate document record",
	},
	{
		name = "04-syntax-after-schema",
		input = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n" + `{"k":"el","id":"a"}` + "\n" + `{` + "\n",
		ok = false,
		line = 3,
		has_field = false,
		field = "",
		message = "EOF while parsing an object at line 1 column 1",
	},
	{
		name = "05-numbers",
		input = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[],"a":9007199254740993,"b":-0,"c":1.50,"d":1E2,"e":1e-7,"f":18446744073709551616,"g":0.1,"h":-5,"i":2.5e0,"j":-9223372036854775808,"k2":18446744073709551615,"l":1e-999}` + "\n",
		ok = true,
		output = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[],"a":9007199254740993,"b":-0.0,"c":1.5,"d":100.0,"e":1e-7,"f":1.8446744073709552e+19,"g":0.1,"h":-5,"i":2.5,"j":-9223372036854775808,"k2":18446744073709551615,"l":0.0}` + "\n" + `{"k":"scene","id":"main","name":"Main"}` + "\n",
		reload_ok = true,
	},
	{
		name = "06-order-scene-fill",
		input = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n" + `{"k":"scene","id":"s2","name":"Two","order":"b"}` + "\n" + `{"k":"scene","id":"s1","name":"One","order":"a"}` + "\n" + `{"k":"el","id":"e2","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"b"}` + "\n" + `{"k":"el","id":"e1","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"a","s":"s2"}` + "\n" + `{"k":"conn","id":"c","from":{"pt":[0,0]},"to":{"el":"e1","port":"p","pos":0.12345},"z":"a"}` + "\n",
		ok = true,
		output = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n" + `{"k":"scene","id":"s1","name":"One","order":"a"}` + "\n" + `{"k":"scene","id":"s2","name":"Two","order":"b"}` + "\n" + `{"k":"el","id":"e1","s":"s2","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"a"}` + "\n" + `{"k":"el","id":"e2","s":"s2","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"b"}` + "\n" + `{"k":"conn","id":"c","s":"s2","from":{"pt":[0,0]},"to":{"el":"e1","port":"p","pos":0.1235},"routing":"straight","axis":"auto","heads":{},"z":"a"}` + "\n",
		reload_ok = true,
	},
	{
		name = "07-unknown-sorted",
		input = `{"k":"doc","v":1,"id":"d","title":"T","unknown_records":[{"kind":"mid","data":{"q":1}},["arr",{"w":2}]],"unknownRecords":[1],"snake_case":true}` + "\n" + `{"k":"zeta","b":1}` + "\n" + `{"k":"alpha","z":1}` + "\n" + `{"k":"alpha","a":2}` + "\n" + `{"k":""}` + "\n" + `{"k":"zzz","style":{}}` + "\n" + `{"k":"alpha","a":2}` + "\n",
		ok = true,
		output = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[],"snake_case":true}` + "\n" + `{"k":"scene","id":"main","name":"Main"}` + "\n" + `{"k":""}` + "\n" + `{"k":"alpha","a":2}` + "\n" + `{"k":"alpha","a":2}` + "\n" + `{"k":"alpha","z":1}` + "\n" + `{"k":"arr","w":2}` + "\n" + `{"k":"mid","q":1}` + "\n" + `{"k":"zeta","b":1}` + "\n" + `{"k":"zzz"}` + "\n",
		reload_ok = true,
	},
	{
		name = "08-quantize",
		input = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n" + `{"k":"el","id":"a","shape":"r","x":0.005,"y":-0.005,"w":1.234,"h":4,"rot":-0.001,"z":"a","style":{"opacity":0.00005,"fill":"red"},"labelBounds":[0.126,1,2,3.456]}` + "\n",
		ok = true,
		output = `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}` + "\n" + `{"k":"scene","id":"main","name":"Main"}` + "\n" + `{"k":"el","id":"a","shape":"r","x":0.01,"y":-0.01,"w":1.23,"h":4,"z":"a","style":{"fill":"red","opacity":0.0001},"labelBounds":[0.13,1,2,3.46]}` + "\n",
		reload_ok = true,
	},
	{
		name = "09-blank-lines",
		input = "\n\n",
		ok = false,
		line = 0,
		has_field = true,
		field = "k",
		message = "missing document record",
	},
	{
		name = "10-lone-surrogate",
		input = `{"k":"doc","v":1,"id":"\ud800","title":"t"}` + "\n",
		ok = false,
		line = 1,
		has_field = false,
		field = "",
		message = "unexpected end of hex escape at line 1 column 30",
	},
}
