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
