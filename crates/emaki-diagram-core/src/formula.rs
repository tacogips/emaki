//! Integer fixed-point diagram formula primitives.

pub const ANGLE_UNIT: i64 = 60_000;
pub const FULL_CIRCLE: i64 = 21_600_000;
pub const TRIG_SCALE: i64 = 1_000_000;
pub const COORD_SCALE: i64 = 100;

const SIN_QUARTER: [i64; 91] = [
    0, 17452, 34899, 52336, 69756, 87156, 104528, 121869, 139173, 156434, 173648, 190809, 207912,
    224951, 241922, 258819, 275637, 292372, 309017, 325568, 342020, 358368, 374607, 390731, 406737,
    422618, 438371, 453990, 469472, 484810, 500000, 515038, 529919, 544639, 559193, 573576, 587785,
    601815, 615661, 629320, 642788, 656059, 669131, 681998, 694658, 707107, 719340, 731354, 743145,
    754710, 766044, 777146, 788011, 798636, 809017, 819152, 829038, 838671, 848048, 857167, 866025,
    874620, 882948, 891007, 898794, 906308, 913545, 920505, 927184, 933580, 939693, 945519, 951057,
    956305, 961262, 965926, 970296, 974370, 978148, 981627, 984808, 987688, 990268, 992546, 994522,
    996195, 997564, 998630, 999391, 999848, 1000000,
];

fn quarter(angle: i64) -> i64 {
    let degree = (angle / ANGLE_UNIT) as usize;
    let remainder = angle % ANGLE_UNIT;
    let a = SIN_QUARTER.get(degree).copied().unwrap_or(TRIG_SCALE);
    let b = SIN_QUARTER.get(degree + 1).copied().unwrap_or(TRIG_SCALE);
    (a * (ANGLE_UNIT - remainder) + b * remainder) / ANGLE_UNIT
}

pub fn sin_fixed(angle60k: i64) -> i64 {
    let phase = angle60k.rem_euclid(FULL_CIRCLE);
    match phase {
        0..=5_400_000 => quarter(phase),
        5_400_001..=10_800_000 => quarter(10_800_000 - phase),
        10_800_001..=16_200_000 => -quarter(phase - 10_800_000),
        _ => -quarter(FULL_CIRCLE - phase),
    }
}

pub fn cos_fixed(angle60k: i64) -> i64 {
    sin_fixed((i128::from(angle60k) + 5_400_000).rem_euclid(i128::from(FULL_CIRCLE)) as i64)
}

use std::collections::BTreeMap;
use std::str::FromStr;

const ATAN_TABLE: [i64; 65] = [
    0, 53710, 107395, 161027, 214580, 268030, 321350, 374515, 427501, 480284, 532840, 585145,
    637179, 688919, 740345, 791437, 842175, 892541, 942518, 992090, 1041241, 1089957, 1138224,
    1186030, 1233363, 1280212, 1326567, 1372420, 1417763, 1462588, 1506890, 1550663, 1593903,
    1636606, 1678768, 1720389, 1761465, 1801997, 1841983, 1881425, 1920323, 1958678, 1996493,
    2033770, 2070511, 2106721, 2142401, 2177558, 2212194, 2246314, 2279924, 2313028, 2345632,
    2377740, 2409360, 2440496, 2471156, 2501344, 2531067, 2560331, 2589143, 2617510, 2645437,
    2672932, 2700000,
];

pub fn isqrt(n: u128) -> i64 {
    n.isqrt() as i64
}

pub fn atan2_fixed(x: i64, y: i64) -> i64 {
    let (ax, ay) = (u128::from(x.unsigned_abs()), u128::from(y.unsigned_abs()));
    let octant = |small: u128, large: u128| -> i64 {
        if large == 0 {
            return 0;
        }
        let scaled = small * 64;
        let k = (scaled / large) as usize;
        let rem = scaled % large;
        let a = ATAN_TABLE.get(k).copied().unwrap_or(2_700_000) as u128;
        let b = ATAN_TABLE.get(k + 1).copied().unwrap_or(2_700_000) as u128;
        ((a * (large - rem) + b * rem) / large) as i64
    };
    let base = if ax >= ay {
        octant(ay, ax)
    } else {
        5_400_000 - octant(ax, ay)
    };
    if x >= 0 {
        if y >= 0 { base } else { -base }
    } else if y >= 0 {
        10_800_000 - base
    } else {
        base - 10_800_000
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GuideOp {
    MulDiv,
    AddSub,
    AddDiv,
    IfElse,
    Abs,
    At2,
    Cat2,
    Cos,
    Max,
    Min,
    Mod,
    Pin,
    Sat2,
    Sin,
    Sqrt,
    Tan,
    Val,
}
impl GuideOp {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::MulDiv => "*/",
            Self::AddSub => "+-",
            Self::AddDiv => "+/",
            Self::IfElse => "?:",
            Self::Abs => "abs",
            Self::At2 => "at2",
            Self::Cat2 => "cat2",
            Self::Cos => "cos",
            Self::Max => "max",
            Self::Min => "min",
            Self::Mod => "mod",
            Self::Pin => "pin",
            Self::Sat2 => "sat2",
            Self::Sin => "sin",
            Self::Sqrt => "sqrt",
            Self::Tan => "tan",
            Self::Val => "val",
        }
    }
}
impl FromStr for GuideOp {
    type Err = ();
    fn from_str(s: &str) -> Result<Self, Self::Err> {
        [
            Self::MulDiv,
            Self::AddSub,
            Self::AddDiv,
            Self::IfElse,
            Self::Abs,
            Self::At2,
            Self::Cat2,
            Self::Cos,
            Self::Max,
            Self::Min,
            Self::Mod,
            Self::Pin,
            Self::Sat2,
            Self::Sin,
            Self::Sqrt,
            Self::Tan,
            Self::Val,
        ]
        .into_iter()
        .find(|op| op.as_str() == s)
        .ok_or(())
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum GuideArg {
    Lit(i64),
    Var(String),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Guide {
    pub name: String,
    pub op: GuideOp,
    pub args: Vec<GuideArg>,
}

pub fn eval_op(op: GuideOp, x: i64, y: i64, z: i64) -> i64 {
    let (a, b, c) = (i128::from(x), i128::from(y), i128::from(z));
    let div = |n: i128, d: i128| if d == 0 { 0 } else { n / d };
    let square = |v: i64| {
        let u = u128::from(v.unsigned_abs());
        u * u
    };
    let radius = || (square(y) + square(z)).isqrt() as i128;
    match op {
        GuideOp::MulDiv => div(a * b, c) as i64,
        GuideOp::AddSub => (a + b - c) as i64,
        GuideOp::AddDiv => div(a + b, c) as i64,
        GuideOp::IfElse => {
            if x > 0 {
                y
            } else {
                z
            }
        }
        GuideOp::Abs => a.abs() as i64,
        GuideOp::At2 => atan2_fixed(x, y),
        GuideOp::Cat2 => {
            let r = radius();
            if r == 0 { x } else { div(a * b, r) as i64 }
        }
        GuideOp::Sat2 => {
            let r = radius();
            if r == 0 { 0 } else { div(a * c, r) as i64 }
        }
        GuideOp::Cos => div(a * i128::from(cos_fixed(y)), i128::from(TRIG_SCALE)) as i64,
        GuideOp::Sin => div(a * i128::from(sin_fixed(y)), i128::from(TRIG_SCALE)) as i64,
        GuideOp::Tan => div(a * i128::from(sin_fixed(y)), i128::from(cos_fixed(y))) as i64,
        GuideOp::Max => x.max(y),
        GuideOp::Min => x.min(y),
        GuideOp::Mod => isqrt(square(x) + square(y) + square(z)),
        GuideOp::Pin => {
            if y < x {
                x
            } else if y > z {
                z
            } else {
                y
            }
        }
        GuideOp::Sqrt => {
            if x <= 0 {
                0
            } else {
                isqrt(x as u128)
            }
        }
        GuideOp::Val => x,
    }
}

const BUILTINS: [&str; 41] = [
    "l", "t", "r", "b", "w", "h", "hc", "vc", "ss", "ls", "ssd2", "ssd4", "ssd6", "ssd8", "ssd16",
    "ssd32", "wd2", "wd3", "wd4", "wd5", "wd6", "wd8", "wd10", "wd12", "wd32", "hd2", "hd3", "hd4",
    "hd5", "hd6", "hd8", "hd10", "hd12", "hd32", "cd2", "cd4", "cd8", "3cd4", "3cd8", "5cd8",
    "7cd8",
];
pub fn builtin_var_by_id(id: u32, w: i64, h: i64) -> Option<i64> {
    let ss = w.min(h);
    let ls = w.max(h);
    Some(match id {
        0 | 1 => 0,
        2 | 4 => w,
        3 | 5 => h,
        6 => w / 2,
        7 => h / 2,
        8 => ss,
        9 => ls,
        10..=15 => ss / [2, 4, 6, 8, 16, 32][(id - 10) as usize],
        16..=24 => w / [2, 3, 4, 5, 6, 8, 10, 12, 32][(id - 16) as usize],
        25..=33 => h / [2, 3, 4, 5, 6, 8, 10, 12, 32][(id - 25) as usize],
        34..=40 => [
            10_800_000, 5_400_000, 2_700_000, 16_200_000, 8_100_000, 13_500_000, 18_900_000,
        ][(id - 34) as usize],
        _ => return None,
    })
}
pub fn builtin_var(name: &str, w: i64, h: i64) -> Option<i64> {
    BUILTINS
        .iter()
        .position(|&s| s == name)
        .and_then(|id| builtin_var_by_id(id as u32, w, h))
}
pub fn eval_guides(
    w: i64,
    h: i64,
    av_lst: &[(String, i64)],
    adj_overrides: &BTreeMap<String, i64>,
    gd_lst: &[Guide],
) -> BTreeMap<String, i64> {
    let mut env = BTreeMap::new();
    for (name, value) in av_lst {
        env.insert(name.clone(), *adj_overrides.get(name).unwrap_or(value));
    }
    for g in gd_lst {
        let arg = |i| match g.args.get(i) {
            Some(GuideArg::Lit(v)) => *v,
            Some(GuideArg::Var(v)) => env
                .get(v)
                .copied()
                .or_else(|| builtin_var(v, w, h))
                .unwrap_or(0),
            None => 0,
        };
        env.insert(g.name.clone(), eval_op(g.op, arg(0), arg(1), arg(2)));
    }
    env
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GuideArgById {
    Lit(i64),
    Var(u32),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GuideById {
    pub name: u32,
    pub op: GuideOp,
    pub args: [GuideArgById; 3],
}
pub fn eval_guides_by_id(
    w: i64,
    h: i64,
    av_lst: &[(u32, i64)],
    gd_lst: &[GuideById],
) -> BTreeMap<u32, i64> {
    let mut env = BTreeMap::new();
    for &(id, value) in av_lst.iter().rev() {
        env.insert(id, value);
    }
    for g in gd_lst {
        let arg = |a| match a {
            GuideArgById::Lit(v) => v,
            GuideArgById::Var(id) => env
                .get(&id)
                .copied()
                .or_else(|| builtin_var_by_id(id, w, h))
                .unwrap_or(0),
        };
        env.insert(
            g.name,
            eval_op(g.op, arg(g.args[0]), arg(g.args[1]), arg(g.args[2])),
        );
    }
    env
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn formula_contract() {
        assert_eq!(eval_op(GuideOp::Cat2, 7, 0, 0), 7);
        assert_eq!(eval_op(GuideOp::Sat2, 7, 0, 0), 0);
        assert_eq!(eval_op(GuideOp::Cat2, 1, i64::MIN, 0), -1);
        assert_eq!(eval_op(GuideOp::Sat2, 1, 0, i64::MIN), -1);
        assert_eq!(eval_op(GuideOp::Sqrt, -5, 0, 0), 0);
        assert_eq!(eval_op(GuideOp::MulDiv, 5, 7, 0), 0);
        assert_eq!(eval_op(GuideOp::Pin, 9, 5, 1), 9);
        let guides = [
            Guide {
                name: "a".into(),
                op: GuideOp::Val,
                args: vec![GuideArg::Var("wd2".into())],
            },
            Guide {
                name: "b".into(),
                op: GuideOp::AddSub,
                args: vec![
                    GuideArg::Var("a".into()),
                    GuideArg::Lit(3),
                    GuideArg::Lit(1),
                ],
            },
        ];
        assert_eq!(eval_guides(10, 20, &[], &BTreeMap::new(), &guides)["b"], 7);
    }
}

#[cfg(test)]
mod operator_tests {
    use super::*;
    #[test]
    fn formula_operators_and_numeric_guides() {
        let cases = [
            (GuideOp::MulDiv, 6, 7, 3, 14),
            (GuideOp::AddSub, 6, 7, 3, 10),
            (GuideOp::AddDiv, 6, 7, 3, 4),
            (GuideOp::IfElse, -1, 7, 3, 3),
            (GuideOp::Abs, -6, 0, 0, 6),
            (GuideOp::At2, 1, 0, 0, 0),
            (GuideOp::Cat2, 10, 3, 4, 6),
            (GuideOp::Cos, 10, 0, 0, 10),
            (GuideOp::Max, 2, 3, 0, 3),
            (GuideOp::Min, 2, 3, 0, 2),
            (GuideOp::Mod, 3, 4, 0, 5),
            (GuideOp::Pin, 1, 5, 3, 3),
            (GuideOp::Sat2, 10, 3, 4, 8),
            (GuideOp::Sin, 10, 5_400_000, 0, 10),
            (GuideOp::Sqrt, 15, 0, 0, 3),
            (GuideOp::Tan, 10, 0, 0, 0),
            (GuideOp::Val, -7, 0, 0, -7),
        ];
        for (op, x, y, z, expected) in cases {
            assert_eq!(eval_op(op, x, y, z), expected);
            assert_eq!(op.as_str().parse::<GuideOp>(), Ok(op));
        }
        let guides = [
            GuideById {
                name: 50,
                op: GuideOp::AddSub,
                args: [
                    GuideArgById::Var(16),
                    GuideArgById::Var(60),
                    GuideArgById::Lit(1),
                ],
            },
            GuideById {
                name: 51,
                op: GuideOp::Val,
                args: [
                    GuideArgById::Var(50),
                    GuideArgById::Lit(0),
                    GuideArgById::Lit(0),
                ],
            },
        ];
        assert_eq!(eval_guides_by_id(10, 20, &[(60, 3)], &guides)[&51], 7);
    }
}
