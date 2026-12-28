// Stands in for a picture library, as `sharp`: it gives the bytes back
// as they are.
export async function resize(photo: Uint8Array, _width: number): Promise<Uint8Array> {
  return photo;
}
