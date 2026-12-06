import React from 'react';
import AnimatedNumber from './AnimatedNumber';

export default function AnimatedTime({ seconds }) {
  const value = Math.floor(seconds);
  if (value < 60)
    return (
      <>
        <AnimatedNumber value={value} /> с
      </>
    );
  const minutes = Math.floor(value / 60);
  if (minutes < 60)
    return (
      <>
        <AnimatedNumber value={minutes} /> мин
      </>
    );
  return (
    <>
      <AnimatedNumber value={Math.floor(minutes / 60)} /> ч <AnimatedNumber value={minutes % 60} />{' '}
      мин
    </>
  );
}
