fn main() {
    let texts = ["A😀に\nB\n日本語\tfoo_bar !!!  ", "αβ…？ 😀\n猫\n\ncombi\u{301}", "", "abc\n"];
    let keys = ["left","right","up","down","home","end","backspace","delete",
                "enter","tab","😀","猫","a","e","f","b","p","n","h","d","k","u","w","missing",
                "w","w","k","u","left","right","up","down"];
    let mut random = 987654321u32;
    let mut next = || {
        random = random.wrapping_mul(1664525).wrapping_add(1013904223);
        (random >> 8) as usize
    };
    for i in 0..4096 {
        let text = texts[next() % texts.len()];
        let n = text.encode_utf16().count();
        let a = next() % (n+3);
        let b = if i%3 == 0 {next() % (n+3)} else {a};
        let key = keys[i%keys.len()];
        let flags = if i%32 >= 24 {2} else {next()%8};
        let mods = KeyMods{shift: flags&1!=0, ctrl: flags&2!=0, alt: flags&4!=0, cmd:false};
        let mut engine = EditorEngine::new(text, Default::default());
        engine.set_selection(Selection{anchor:utf16_to_byte(text,a), head:utf16_to_byte(text,b)});
        if let Some(cmd) = map_keystroke(key,mods,false,true) {
            apply_command(&mut engine,&cmd);
        }
        let s = engine.selection();
        print!("{text}|{a}|{b}|{key}|{flags}|{}|{}|{}\0", s.anchor, s.head, engine.doc().as_str());
    }
}
