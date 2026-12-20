//======================================================================================================================
// Random draws
//======================================================================================================================
export interface Rng {
    /** Draw a uniformly distributed integer in [0, bound). */
    nextUintLessThan(bound: number): number;
}

//----------------------------------------------------------------------------------------------------------------------
export function randomSeed(): bigint {
    return globalThis.crypto.getRandomValues(new BigUint64Array(1))[0];
}

//======================================================================================================================
// SplitMix64
//======================================================================================================================
const RANGE = 1n << 64n;

//----------------------------------------------------------------------------------------------------------------------
const MASK = RANGE - 1n;

//----------------------------------------------------------------------------------------------------------------------
export class SplitMix64 implements Rng {
    private state: bigint;

    constructor(seed: bigint) {
        this.state = seed & MASK;
    }

    nextBigInt(): bigint {
        this.state = (this.state + 0x9e3779b97f4a7c15n) & MASK;
        let z = this.state;
        z = ((z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n) & MASK;
        z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & MASK;
        return z ^ (z >> 31n);
    }

    nextUintLessThan(bound: number): number {
        if (!Number.isSafeInteger(bound) || bound <= 0) {
            throw new RangeError("bound must be a positive safe integer");
        }

        // Reject the incomplete block so each remainder has exactly the same number of preimages.
        const width = BigInt(bound);
        const limit = RANGE - RANGE % width;
        let value = this.nextBigInt();
        while (value >= limit) {
            value = this.nextBigInt();
        }
        return Number(value % width);
    }
}
