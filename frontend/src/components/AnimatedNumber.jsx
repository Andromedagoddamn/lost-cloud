import React from 'react';
import NumberFlow from '@number-flow/react';

const spinTiming = { duration: 260, easing: 'cubic-bezier(0.22, 1, 0.36, 1)' };
const opacityTiming = { duration: 160, easing: 'ease-out' };

export default function AnimatedNumber({ value, format }) {
  return (
    <NumberFlow
      value={value}
      format={format}
      locales="ru-RU"
      spinTiming={spinTiming}
      transformTiming={spinTiming}
      opacityTiming={opacityTiming}
    />
  );
}
